---
kind: lesson
title: 'containerd down: the CRI is gone and nothing will schedule'
description: |
  The node's container runtime won't start, so the kubelet has no CRI to
  drive — pods stay Pending or dead and crictl can't connect. You'll diagnose
  from the runtime side (crictl, systemctl, the runtime's own log), clear the
  broken containerd config, and watch the node accept workloads again.
name: containerd-down
slug: containerd-down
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
      T=/var/lib/rancher/k3s/agent/etc/containerd/config.toml.tmpl

      # The lab terminal runs as learner; this is how it gets root on the node.
      echo 'root:kubelings' | /usr/sbin/chpasswd

      # tmpfiles runs before k3s at boot, so a reboot clears the break and a lab
      # left broken still comes back with a working runtime.
      echo "r $T" >/etc/tmpfiles.d/kubelings-containerd-down.conf

      # Break containerd the way a bad config change does: a template override
      # that renders invalid TOML. k3s writes config.toml from it at startup,
      # containerd exits on the parse error, and k3s exits with it.
      cat >"$T" <<'EOF'
      {{ template "base" . }}

      # Registry mirror directory, rolled out with change ticket OPS-5188.
      [plugins.'io.containerd.cri.v1.images'.registry
        config_path = "/var/lib/rancher/k3s/agent/etc/containerd/certs.d"
      EOF
      systemctl restart k3s >/dev/null 2>&1 || true

      echo "containerd on this node is down: no CRI socket, the kubelet can't run pods."
      echo "On k3s the runtime is a child of the k3s service, so kubectl is down too."
      echo
      echo "Get root on the node and diagnose from the runtime side:"
      echo "    su -                      # password: kubelings"
      echo "    crictl ps                 # connection refused — the socket is gone"
      echo "    systemctl status k3s"
      echo "    journalctl -u k3s -n 200 --no-pager | grep -i containerd"
      echo
      echo "Fix the runtime config, restart k3s, and confirm the node can schedule again."
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    user: root
    timeout_seconds: 120
    run: |
      if ! systemctl is-active -q k3s; then
        echo "not yet: k3s (and the containerd it runs) isn't running."
        echo "         journalctl -u k3s -n 50 --no-pager | grep -i containerd"
        echo "         tail /var/lib/rancher/k3s/agent/containerd/containerd.log"
        exit 1
      fi

      # A live CRI must answer crictl — this is what the kubelet also depends on.
      if ! k3s crictl version >/dev/null 2>&1; then
        echo "not yet: k3s is 'active' but crictl can't talk to the CRI socket."
        echo "         crictl version   # inspect the endpoint error"
        echo "         tail /var/lib/rancher/k3s/agent/containerd/containerd.log"
        exit 1
      fi

      # With the CRI back, the kubelet reconnects and the node returns to Ready.
      ready="$(kubectl --request-timeout=5s get nodes \
        -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
      if [ "$ready" != "True" ]; then
        echo "not yet: containerd is up but the node is Ready=${ready:-unknown} — give"
        echo "         the kubelet a few seconds to reconnect to the CRI, then re-check."
        exit 1
      fi

      echo "PASS — containerd is running, crictl talks to it, and the node is Ready."
      echo
      k3s crictl version 2>/dev/null | head -4 || true
---
