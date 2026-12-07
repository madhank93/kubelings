---
kind: lesson
title: 'etcd: the one source of truth'
description: |
  Every object you have ever created lives as a key in etcd. Write a ConfigMap,
  then find it byte-for-byte inside etcd at /registry/... — and understand why
  "the API server is stateless" and "back up etcd or lose everything" are the
  same fact.
name: etcd-truth
slug: etcd-truth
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
      # Clean slate for the sentinel the learner will create.
      kubectl -n "$NS" delete configmap etcd-proof --ignore-not-found
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    run: |
      NS=kubelings
      val=$(kubectl -n "$NS" get configmap etcd-proof -o jsonpath='{.data.marker}' 2>/dev/null)
      if [ "$val" != "i-was-here" ]; then
        echo "not yet: create ConfigMap 'etcd-proof' in $NS with data key marker=i-was-here, then find it in etcd"; exit 1
      fi
      echo "PASS — the object exists via the API AND (as the unit shows) sits at /registry/configmaps/$NS/etcd-proof in etcd. Same fact, two views."
---
