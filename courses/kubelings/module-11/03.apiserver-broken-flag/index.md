---
kind: lesson
title: 'you broke the control plane: kube-apiserver in a crash loop'
description: |
  A bad kube-apiserver flag in the k3s server config sends the whole k3s
  process into a crash loop and the API server is gone — kubectl is dead
  cluster-wide. This is the exam's "you broke the control plane, fix it" task:
  with no API to query, you drop to the host, read the service journal for the
  flag it dies on, correct the config, and restart the server.
name: apiserver-broken-flag
slug: apiserver-broken-flag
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
      F=$D/50-apiserver-tuning.yaml

      # The lab terminal runs as learner; this is how it gets root on the node.
      echo 'root:kubelings' | /usr/sbin/chpasswd

      # tmpfiles runs before k3s at boot, so a reboot clears the break and a lab
      # left broken still comes back with a working API.
      echo "r $F" >/etc/tmpfiles.d/kubelings-apiserver-broken-flag.conf

      # A drop-in carrying a flag kube-apiserver doesn't recognise. k3s runs the
      # API server in-process, so it exits at startup and systemd keeps
      # restarting the whole service.
      mkdir -p "$D"
      cat >"$F" <<'EOF'
      # kube-apiserver tuning, rolled out with change ticket OPS-4471.
      kube-apiserver-arg+:
        - kubelings-invalid-flag=true
      EOF
      systemctl restart k3s >/dev/null 2>&1 || true

      echo "k3s on this node is crash-looping — the API is down."
      echo "kubectl will fail until you fix it."
      echo
      echo "With no API to ask, get root on the node and read the service journal:"
      echo "    su -                              # password: kubelings"
      echo "    systemctl status k3s"
      echo "    journalctl -u k3s -n 200 --no-pager | grep -iE 'error|flag'"
      echo
      echo "Then find the bad flag under /etc/rancher/k3s/, remove it, and"
      echo "restart k3s."
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    user: root
    timeout_seconds: 120
    run: |
      if grep -rqs 'kubelings-invalid-flag' /etc/rancher/k3s/; then
        echo "not yet: the bad flag is still in the k3s server config:"
        grep -rls 'kubelings-invalid-flag' /etc/rancher/k3s/ | sed 's/^/           /'
        echo "         Remove it, then: systemctl restart k3s"
        exit 1
      fi

      if ! systemctl is-active -q k3s; then
        echo "not yet: the config is clean, but k3s isn't running."
        echo "         systemctl restart k3s"
        echo "         journalctl -u k3s -n 50 --no-pager   # any remaining startup error?"
        exit 1
      fi

      # The real test: is the API server actually serving again?
      if ! kubectl --request-timeout=5s get --raw=/readyz >/dev/null 2>&1; then
        echo "not yet: k3s is up but the API server isn't ready yet."
        echo "         Give it a few seconds after the restart, then check again."
        exit 1
      fi

      echo "PASS — the config is clean and kube-apiserver is serving again."
      echo
      kubectl get --raw='/readyz?verbose' 2>/dev/null | tail -3 || true
      kubectl get nodes 2>/dev/null || true
---
