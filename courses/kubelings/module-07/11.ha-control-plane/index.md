---
kind: lesson
title: 'HA control plane: three of everything'
description: |
  What it takes for the control plane to survive losing a node: stacked vs
  external etcd, the fixed registration address, joining more server nodes,
  who load-balances the apiserver, and how the singleton controllers pick a
  leader. Then run the leader-election half for real — kill the scheduler's
  Lease holder and prove a new identity acquires it.
name: ha-control-plane
slug: ha-control-plane
createdAt: "2026-07-13"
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
      BASE=/root/kubelings-ha-baseline
      # k3s starts on SQLite (through kine); cluster-init migrates the data into
      # embedded etcd on the next start. One-way, and kept for later lessons.
      # k3s only turns on leader election with an HA-capable datastore.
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

      holder=""
      for _ in $(seq 60); do
        holder="$(kubectl -n kube-system get lease kube-scheduler \
          -o jsonpath='{.spec.holderIdentity}' 2>/dev/null || true)"
        [ -n "$holder" ] && break
        sleep 2
      done
      if [ -z "$holder" ]; then
        echo "could not read the kube-scheduler Lease — is the control plane up?"
        exit 1
      fi

      printf 'SCHED_HOLDER=%s\n' "$holder" >"$BASE"
      chmod 600 "$BASE"

      echo "The singleton controllers elect a leader through a Lease object."
      echo "Right now the kube-scheduler Lease is held by:"
      echo
      echo "    $holder"
      echo
      kubectl -n kube-system get leases kube-scheduler kube-controller-manager 2>/dev/null || true
      echo
      echo "The holderIdentity is <node>_<uuid> — a specific *process*. Kill the"
      echo "current scheduler leader and a NEW identity has to acquire the Lease"
      echo "before scheduling resumes. Make that happen."
      echo
      echo "Root on this node: su -   (password: kubelings)"
      echo "(baseline in $BASE — don't edit it, the check reads it)"
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    user: root
    run: |
      BASE=/root/kubelings-ha-baseline

      if [ ! -s "$BASE" ]; then
        echo "not yet: baseline file $BASE is missing — re-run init for this lesson."
        exit 1
      fi
      # shellcheck disable=SC1090
      . "$BASE"

      now_holder="$(kubectl -n kube-system get lease kube-scheduler \
        -o jsonpath='{.spec.holderIdentity}' 2>/dev/null || true)"

      if [ -z "$now_holder" ]; then
        echo "not yet: the kube-scheduler Lease has no holder right now."
        echo "         The old leader is gone but nothing has acquired it yet —"
        echo "         give k3s a few seconds to finish starting."
        exit 1
      fi

      if [ "$now_holder" = "${SCHED_HOLDER:-}" ]; then
        echo "not yet: the kube-scheduler Lease is still held by the same identity:"
        echo "           $now_holder"
        echo "         That process is still alive. On k3s the scheduler runs inside"
        echo "         the k3s process — there is no scheduler pod to delete. Restart"
        echo "         the process that holds the Lease, as root:"
        echo "           systemctl restart k3s"
        exit 1
      fi

      # A changed holder is only half the story — the new leader must actually
      # be alive and renewing, or scheduling is dead, not failed-over.
      renew="$(kubectl -n kube-system get lease kube-scheduler \
        -o jsonpath='{.spec.renewTime}' 2>/dev/null || true)"
      renew_epoch="$(date -d "$renew" +%s 2>/dev/null || echo 0)"
      now_epoch="$(date +%s)"
      if [ "$((now_epoch - renew_epoch))" -gt 60 ]; then
        echo "not yet: a new identity holds the Lease ($now_holder) but it hasn't"
        echo "         renewed in over a minute — the new leader may not be healthy."
        echo "         systemctl status k3s; journalctl -u k3s -n 50 --no-pager"
        exit 1
      fi

      echo "PASS — the leader died and a new identity acquired the Lease:"
      echo "    was: ${SCHED_HOLDER}"
      echo "    now: ${now_holder}   (renewing, alive)"
      echo
      kubectl -n kube-system get leases kube-scheduler 2>/dev/null || true
---
