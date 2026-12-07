---
kind: lesson
title: 'etcd backup & restore: the runbook you rehearse before you need it'
description: |
  Actually do it: snapshot etcd, destroy the object, restore it back — on
  this lab's k3s embedded etcd, with the kubeadm runbook alongside. The
  restore's new-cluster semantics, the flags everyone fumbles, and why
  Reddit's Pi-Day recovery took five hours. The last lesson of "etcd is the
  cluster" — knowing how to put it back, rehearsed rather than read.
name: etcd-backup-restore
slug: etcd-backup-restore
createdAt: "2026-07-07"
playground:
  name: k8s-omni
tasks:
  init_scenario:
    init: true
    machine: cplane-01
    user: root
    timeout_seconds: 240
    run: |
      set -euo pipefail
      NS=kubelings
      BASE=/root/kubelings-etcd-baseline
      # k3s starts on SQLite (through kine); cluster-init migrates the data into
      # embedded etcd on the next start. One-way, and kept for later lessons.
      if [ ! -d /var/lib/rancher/k3s/server/db/etcd ]; then
        mkdir -p /etc/rancher/k3s/config.yaml.d
        echo 'cluster-init: true' >/etc/rancher/k3s/config.yaml.d/10-embedded-etcd.yaml
        systemctl restart k3s
      fi
      # etcdctl isn't shipped with k3s: install a pinned, checksummed release once.
      if ! command -v etcdctl >/dev/null; then
        V=v3.7.4 T=$(mktemp -d)
        curl -fsSL -o "$T/e.tgz" "https://github.com/etcd-io/etcd/releases/download/$V/etcd-$V-linux-amd64.tar.gz"
        echo "a0d47d07d081c12611fe69dc81a16ae8dd758401c0fe3a83d508823a1dac558e  $T/e.tgz" | sha256sum -c - >/dev/null
        tar -xzf "$T/e.tgz" -C "$T" --strip-components=1 "etcd-$V-linux-amd64/etcdctl" "etcd-$V-linux-amd64/etcdutl"
        install -m 755 "$T/etcdctl" "$T/etcdutl" /usr/local/bin/
        rm -rf "$T"
      fi
      # The lab terminal runs as learner; this is how it gets root on the node.
      echo 'root:kubelings' | /usr/sbin/chpasswd

      # Undo node state other lessons plant (cordons, taints, labels). A tainted
      # node keeps pods Pending, and NoExecute also stalls the namespace delete.
      for n in $(kubectl get nodes -o name); do
        kubectl uncordon "${n#node/}" >/dev/null
        kubectl taint node "${n#node/}" dedicated- >/dev/null 2>&1 || true
        kubectl taint node "${n#node/}" kubelings/maintenance- >/dev/null 2>&1 || true
        kubectl label node "${n#node/}" kubelings/rack- kubelings.dev/maintenance-done- >/dev/null
      done
      # Start from an empty namespace: setup also runs on a lab that already ran it.
      kubectl delete namespace "$NS" --ignore-not-found --timeout=120s >/dev/null
      kubectl create namespace "$NS"
      kubectl -n "$NS" wait --for=create serviceaccount/default --timeout=30s >/dev/null
      kubectl -n "$NS" delete configmap treasure --ignore-not-found >/dev/null 2>&1 || true
      kubectl -n "$NS" create configmap treasure \
        --from-literal=ledger='the only copy of something that matters' >/dev/null

      uid="$(kubectl -n "$NS" get configmap treasure -o jsonpath='{.metadata.uid}')"

      C=/var/lib/rancher/k3s/server/tls/etcd
      cid="$(etcdctl --endpoints=https://127.0.0.1:2379 --cacert=$C/server-ca.crt \
        --cert=$C/server-client.crt --key=$C/server-client.key \
        endpoint status --write-out=json 2>/dev/null \
        | grep -o '"cluster_id":[0-9]*' | head -1 | cut -d: -f2 || true)"

      rm -rf /backup && mkdir -p /backup
      printf 'treasure_uid=%s\ncluster_id=%s\n' "$uid" "${cid:-0}" >"$BASE"
      chmod 600 "$BASE"

      echo "Created ConfigMap kubelings/treasure — pretend it's the only copy of"
      echo "something that matters."
      echo
      echo "  uid:            $uid"
      echo "  etcd cluster:   ${cid:-unknown}"
      echo
      echo "/backup/ exists and is empty. Nothing is broken yet — that's the point."
      echo "Root on this node: su -   (password: kubelings)"
      echo "(baseline recorded in $BASE — don't edit it, the check reads it)"
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    user: root
    run: |
      NS=kubelings
      BASE=/root/kubelings-etcd-baseline

      if [ ! -s "$BASE" ]; then
        echo "not yet: baseline file $BASE is missing — re-run init for this lesson."
        exit 1
      fi
      # shellcheck disable=SC1090
      . "$BASE"

      if ! systemctl is-active -q k3s || ! kubectl --request-timeout=5s get --raw=/readyz >/dev/null 2>&1; then
        echo "not yet: k3s isn't serving — is the control plane back up?"
        echo "         After a cluster reset, start it again: systemctl start k3s"
        echo "         Stuck in 'activating'? journalctl -u k3s -n 50 --no-pager"
        echo "         ('not a member of the etcd cluster' = the reset ran without"
        echo "          the service's --node-ip; run it again with that flag)"
        exit 1
      fi
      C=/var/lib/rancher/k3s/server/tls/etcd
      cid_now="$(etcdctl --endpoints=https://127.0.0.1:2379 --cacert=$C/server-ca.crt \
        --cert=$C/server-client.crt --key=$C/server-client.key \
        endpoint status --write-out=json 2>/dev/null \
        | grep -o '"cluster_id":[0-9]*' | head -1 | cut -d: -f2 || true)"

      # A restored member believes it is founding a NEW cluster, so the cluster
      # ID changes. Nothing else in this lesson changes it — which makes it an
      # honest signal that a restore actually happened.
      if [ -z "${cid_now:-}" ] || [ "${cid_now:-0}" = "${cluster_id:-0}" ]; then
        echo "not yet: etcd is still running the original cluster (id ${cid_now:-unknown})."
        echo "         No restore has happened yet. The drill is:"
        echo "           1. k3s etcd-snapshot save   (while everything is still fine)"
        echo "           2. delete kubelings/treasure   (the disaster)"
        echo "           3. stop k3s, k3s server --cluster-reset with the snapshot, start k3s"
        exit 1
      fi

      if ! kubectl -n "$NS" get configmap treasure >/dev/null 2>&1; then
        echo "not yet: a restore happened (new etcd cluster id $cid_now) — but"
        echo "         kubelings/treasure is not there."
        echo "         Your snapshot was taken BEFORE the ConfigMap existed, so the"
        echo "         world you restored never had it. A backup is only as good as"
        echo "         its timing: snapshot first, then break things."
        exit 1
      fi

      uid_now="$(kubectl -n "$NS" get configmap treasure -o jsonpath='{.metadata.uid}' 2>/dev/null)"
      if [ "${uid_now:-}" != "${treasure_uid:-}" ]; then
        echo "not yet: kubelings/treasure exists, but it is a different object."
        echo "           expected uid: ${treasure_uid:-?}"
        echo "           actual uid:   ${uid_now:-?}"
        echo "         A restore brings back the original object, identity and all."
        echo "         A hand-recreated ConfigMap with the same name is a new object —"
        echo "         and in a real incident, that difference is every reference,"
        echo "         ownerReference and audit trail that pointed at the old one."
        exit 1
      fi

      echo "PASS — etcd was restored (new cluster id $cid_now) and kubelings/treasure"
      echo "       came back as the same object it always was:"
      echo "         uid $uid_now"
      echo
      echo "You have now rehearsed the thing Reddit did for the first time under"
      echo "pressure, for five hours, on Pi Day."
---
