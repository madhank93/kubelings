---
kind: lesson
title: 'kubelet down: a node goes NotReady from the host up'
description: |
  The node's kubelet won't start — the node has gone NotReady and its pods are
  stranded. This is the failure M8's node-notready triage points at but can't
  reach: someone left an invalid flag in the kubelet's extra args, not
  anything the API can see. Diagnose it with journalctl and systemctl the way
  you would at 3am, clear the bad config, and bring the node back Ready.
name: kubelet-down
slug: kubelet-down
createdAt: "2026-07-23"
playground:
  name: k8s-omni
tasks:
  init_scenario:
    init: true
    machine: cplane-01
    user: root
    timeout_seconds: 180
    run: |
      set -euo pipefail
      D=/etc/rancher/k3s/config.yaml.d
      F=$D/40-kubelet-extra-args.yaml

      # The lab terminal runs as learner; this is how it gets root on the node.
      echo 'root:kubelings' | /usr/sbin/chpasswd

      # tmpfiles runs before k3s at boot, so a reboot clears the break and a lab
      # left broken still comes back with a working node.
      echo "r $F" >/etc/tmpfiles.d/kubelings-kubelet-down.conf

      # Plant the fault a real operator leaves behind: an extra kubelet flag the
      # binary doesn't know. k3s runs the kubelet in-process, so the whole k3s
      # service exits at startup and systemd keeps restarting it.
      mkdir -p "$D"
      cat >"$F" <<'EOF'
      # Extra kubelet flags, rolled out with change ticket OPS-5120.
      kubelet-arg+:
        - kubelings-nonexistent-flag=1
      EOF
      systemctl restart k3s >/dev/null 2>&1 || true

      echo "This node's kubelet is crash-looping and will not stay up."
      echo "On k3s the kubelet lives inside the k3s service, so kubectl is down too."
      echo
      echo "Get root on the node and find out why it won't come up:"
      echo "    su -                              # password: kubelings"
      echo "    systemctl status k3s"
      echo "    journalctl -u k3s -n 200 --no-pager | grep -i kubelet"
      echo
      echo "The service log names the problem. Fix the config under /etc/rancher/k3s/,"
      echo "restart k3s, and confirm the node is Ready again."
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    user: root
    timeout_seconds: 120
    run: |
      if grep -rqs 'kubelings-nonexistent-flag' /etc/rancher/k3s/; then
        echo "not yet: the invalid kubelet flag is still in the k3s config:"
        grep -rls 'kubelings-nonexistent-flag' /etc/rancher/k3s/ | sed 's/^/           /'
        echo "         journalctl -u k3s shows the flag it chokes on. Remove it,"
        echo "         then: systemctl restart k3s"
        exit 1
      fi

      if ! systemctl is-active -q k3s; then
        echo "not yet: the config is clean, but k3s (and its kubelet) isn't running."
        echo "         systemctl restart k3s ; journalctl -u k3s -n 50 --no-pager"
        exit 1
      fi

      ready="$(kubectl --request-timeout=5s get nodes \
        -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
      if [ "$ready" != "True" ]; then
        echo "not yet: k3s is up but the node is Ready=${ready:-unknown}."
        echo "         Give the kubelet a few seconds to post status, then re-check."
        exit 1
      fi

      echo "PASS — the bad flag is gone, the kubelet is running, and the node is Ready."
      echo
      kubectl get nodes -o wide 2>/dev/null || true
---
