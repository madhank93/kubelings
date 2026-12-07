---
kind: lesson
title: 'etcd NOSPACE: the alarm that makes your cluster read-only'
description: |
  etcd has tripped its backend quota — the "mvcc: database space exceeded"
  alarm is armed, writes are refused, and on this k3s server the control plane
  itself can't start. This is the etcd failure that isn't backup/restore (that's
  7.6). You'll read the alarm, defragment the backend to reclaim disk,
  right-size the quota, and clear the alarm — the NOSPACE runbook.
name: etcd-defrag
slug: etcd-defrag
createdAt: "2026-07-23"
playground:
  name: k8s-omni
tasks:
  init_scenario:
    init: true
    machine: cplane-01
    user: root
    timeout_seconds: 300
    run: |
      set -euo pipefail
      D=/etc/rancher/k3s/config.yaml.d
      F=$D/60-etcd-quota.yaml
      # A re-run starts from a healthy server: drop the low quota, start clean.
      if [ -e "$F" ]; then rm -f "$F"; systemctl restart k3s; fi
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
      # tmpfiles runs before k3s at boot, so a reboot clears the low quota and a
      # lab left broken still comes back.
      echo "r $F" >/etc/tmpfiles.d/kubelings-etcd-defrag.conf

      C=/var/lib/rancher/k3s/server/tls/etcd
      ectl() { etcdctl --endpoints=https://127.0.0.1:2379 --cacert=$C/server-ca.crt \
        --cert=$C/server-client.crt --key=$C/server-client.key "$@"; }

      # Set the backend quota BELOW etcd's current on-disk size. k3s writes to
      # etcd while it starts, trips NOSPACE, and exits — a crash loop. No fill loop.
      DB=$(ectl endpoint status -w json 2>/dev/null | grep -o '"dbSize":[0-9]*' | head -1 | cut -d: -f2)
      DB=${DB:-8388608}
      QUOTA=$(( DB * 6 / 10 ))
      [ "$QUOTA" -lt 1048576 ] && QUOTA=1048576
      echo "etcd dbSize=${DB}B — setting an artificially low quota of ${QUOTA}B."
      mkdir -p "$D"
      printf 'etcd-arg+:\n  - quota-backend-bytes=%s\n' "$QUOTA" >"$F"
      systemctl restart k3s >/dev/null 2>&1 || true

      echo
      if journalctl -u k3s --since '-2 min' --no-pager | grep -q 'database space exceeded'; then
        echo "DONE — etcd raised NOSPACE: 'mvcc: database space exceeded'."
      else
        echo "NOTE — k3s is restarting under the new quota; the alarm trips on its next write."
      fi
      echo "k3s can't save its own startup state, so it exits and systemd restarts it."
      echo
      echo "Recover it, as root (su -, password kubelings):"
      echo "  1. see it:     systemctl status k3s; journalctl -u k3s | grep -i 'space exceeded'"
      echo "  2. stop k3s, defragment the backend offline:"
      echo "                 etcdutl defrag --data-dir /var/lib/rancher/k3s/server/db/etcd"
      echo "  3. right-size: fix the quota in $F"
      echo "  4. start k3s, confirm with etcdctl alarm list / endpoint status"
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    user: root
    timeout_seconds: 120
    run: |
      C=/var/lib/rancher/k3s/server/tls/etcd
      ectl() { etcdctl --endpoints=https://127.0.0.1:2379 --cacert=$C/server-ca.crt \
        --cert=$C/server-client.crt --key=$C/server-client.key "$@"; }

      if ! systemctl is-active -q k3s || ! ectl endpoint health >/dev/null 2>&1; then
        echo "not yet: k3s (and the etcd inside it) isn't up."
        echo "         systemctl status k3s; journalctl -u k3s -n 50 --no-pager"
        echo "         'database space exceeded' = the quota is still below the database."
        exit 1
      fi

      if ectl alarm list 2>/dev/null | grep -qi NOSPACE; then
        echo "not yet: the NOSPACE alarm is still armed."
        echo "         Reclaim space and raise the quota, THEN 'etcdctl alarm disarm' —"
        echo "         disarming while still over quota just re-arms on the next write."
        exit 1
      fi

      # The real proof the cluster is writable again: a fresh write must stick
      # AND not re-arm the alarm (which it would if the quota is still too low).
      PROBE="kubelings-defrag-ok-$$"
      kubectl -n kube-system delete configmap "$PROBE" >/dev/null 2>&1 || true
      if ! kubectl --request-timeout=10s -n kube-system create configmap "$PROBE" \
           --from-literal=ok=1 >/dev/null 2>&1; then
        echo "not yet: a test write failed — etcd is still refusing writes."
        exit 1
      fi
      sleep 2
      if ectl alarm list 2>/dev/null | grep -qi NOSPACE; then
        echo "not yet: the write re-armed NOSPACE — the quota is still smaller than"
        echo "         the database. Raise quota-backend-bytes in the k3s config"
        echo "         to a sane value (or remove it: the default is 2 GiB)."
        kubectl -n kube-system delete configmap "$PROBE" >/dev/null 2>&1 || true
        exit 1
      fi
      kubectl -n kube-system delete configmap "$PROBE" >/dev/null 2>&1 || true

      echo "PASS — no NOSPACE alarm, and writes stick. etcd is healthy again."
      echo
      ectl endpoint status -w table 2>/dev/null || true
---
