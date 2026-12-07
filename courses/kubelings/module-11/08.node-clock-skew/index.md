---
kind: lesson
title: 'clock skew: when a node time-travels out of the cluster'
description: |
  A node's clock has drifted far from real time, and suddenly its kubelet
  can't talk to the API server — TLS handshakes fail with "certificate has
  expired or is not yet valid" even though every cert is fine. Time is a
  security input, and a skewed node is an untrusted node. You'll spot the skew,
  put the clock right from an authoritative source, and watch the node rejoin.
name: node-clock-skew
slug: node-clock-skew
createdAt: "2026-07-23"
playground:
  name: k8s-omni
tasks:
  init_scenario:
    init: true
    machine: cplane-01
    user: root
    timeout_seconds: 120
    run: |
      set -euo pipefail
      REF=/root/kubelings-clock-ref

      # The lab terminal runs as learner; this is how it gets root on the node.
      echo 'root:kubelings' | /usr/sbin/chpasswd

      # The true boot time, recorded once per boot while the clock is still
      # right (the VM sets it from the host at boot). The check measures the
      # clock against it, and a re-run skews from it rather than stacking.
      boot=$(cat /proc/sys/kernel/random/boot_id)
      if [ "$(sed -n 1p "$REF" 2>/dev/null)" != "$boot" ]; then
        printf '%s\n%s\n' "$boot" "$(( $(date +%s) - $(cut -d. -f1 /proc/uptime) ))" >"$REF"
      fi
      epoch=$(sed -n 2p "$REF")

      # Step the clock ~400 days back: before every cert k3s issued, so the
      # kubelet's (and kubectl's) TLS to the API server fails "not yet valid".
      # Going back, not forward, so a k3s restart can't rotate certs to the
      # wrong date.
      date -s "@$(( epoch + $(cut -d. -f1 /proc/uptime) - 400*86400 ))" >/dev/null

      echo "This node's clock is now ~400 days behind. kubectl and the kubelet's"
      echo "TLS to the API server fail with x509 'certificate has expired or is"
      echo "not yet valid'."
      echo
      echo "Diagnose as root (su -, password: kubelings):"
      echo "    date"
      echo "    journalctl -u k3s -n 50 --no-pager | grep x509"
      echo
      echo "This VM runs no NTP daemon. Put the clock right from an authoritative"
      echo "source, then confirm the node is Ready again."
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    user: root
    timeout_seconds: 120
    run: |
      REF=/root/kubelings-clock-ref
      if [ "$(sed -n 1p "$REF" 2>/dev/null)" = "$(cat /proc/sys/kernel/random/boot_id)" ]; then
        drift=$(( $(date +%s) - $(sed -n 2p "$REF") - $(cut -d. -f1 /proc/uptime) ))
        if [ "${drift#-}" -gt 120 ]; then
          echo "not yet: the clock is still off by ${drift}s ($(date -u))."
          echo "         Step it to real time — an HTTP Date header is a source that"
          echo "         doesn't need TLS:  curl -sI http://deb.debian.org | grep -i '^date'"
          exit 1
        fi
      fi

      # The cluster's own TLS is the time oracle too: a skewed clock fails x509.
      if ! kubectl --request-timeout=5s get --raw=/readyz >/dev/null 2>&1; then
        echo "not yet: the API server isn't answering over TLS yet."
        echo "         kubectl get --raw=/readyz   # still x509 errors? the clock is off"
        exit 1
      fi

      ready="$(kubectl --request-timeout=5s get nodes \
        -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
      if [ "$ready" != "True" ]; then
        echo "not yet: the node is Ready=${ready:-unknown}. If time only just corrected,"
        echo "         give the kubelet a few seconds to re-establish TLS, then re-check."
        exit 1
      fi

      echo "PASS — the clock is right, TLS validates again, and the node is Ready."
      echo
      date -u
---
