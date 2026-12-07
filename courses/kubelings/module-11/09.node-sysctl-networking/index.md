---
kind: lesson
title: 'pod networking dead: the kernel knobs kubeadm needs'
description: |
  Pods on a node can't route and Service traffic isn't being NAT'd — because the
  kernel prerequisites every node depends on are off: ip_forward and
  bridge-nf-call-iptables (the br_netfilter knob) are 0. You'll restore the
  sysctls at runtime AND persist them so they survive a reboot — the install
  gotcha that bites people on the second boot.
name: node-sysctl-networking
slug: node-sysctl-networking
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

      # The lab terminal runs as learner; this is how it gets root on the node.
      echo 'root:kubelings' | /usr/sbin/chpasswd

      # Break the kernel networking prerequisites at runtime. This kernel builds
      # br_netfilter in, so its sysctl key always exists.
      /usr/sbin/sysctl -w net.ipv4.ip_forward=0 >/dev/null
      /usr/sbin/sysctl -w net.bridge.bridge-nf-call-iptables=0 >/dev/null

      # Strip the PERSISTENCE too — disable any sysctl.d files that would set
      # these back. This is the real trap: fix it at runtime only
      # and the node breaks again on its next reboot.
      for f in /etc/sysctl.conf /etc/sysctl.d/*.conf; do
        [ -f "$f" ] || continue
        if grep -qE 'ip_forward|bridge-nf-call-iptables' "$f" 2>/dev/null; then
          sed -i -E 's/^([[:space:]]*net\.(ipv4\.ip_forward|bridge\.bridge-nf-call-iptables).*)/# kubelings-disabled: \1/' "$f"
        fi
      done

      echo "This node's pod-networking kernel prerequisites are off:"
      echo "    net.ipv4.ip_forward = 0"
      echo "    net.bridge.bridge-nf-call-iptables = 0"
      echo "and any sysctl config that would set them at boot is disabled."
      echo
      echo "Diagnose as root (su -, password: kubelings):"
      echo "    sysctl net.ipv4.ip_forward net.bridge.bridge-nf-call-iptables"
      echo
      echo "Restore the sysctls at runtime AND persist them under /etc/sysctl.d/."
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    user: root
    timeout_seconds: 120
    run: |
      fail=0

      ipf="$(/usr/sbin/sysctl -n net.ipv4.ip_forward 2>/dev/null || echo x)"
      if [ "$ipf" != "1" ]; then
        echo "not yet: net.ipv4.ip_forward is '$ipf', must be 1."
        fail=1
      fi

      brn="$(/usr/sbin/sysctl -n net.bridge.bridge-nf-call-iptables 2>/dev/null || echo x)"
      if [ "$brn" != "1" ]; then
        echo "not yet: net.bridge.bridge-nf-call-iptables is '$brn', must be 1."
        fail=1
      fi

      # Persistence — the point of the lesson. A runtime-only fix reverts on reboot.
      if ! grep -rhsE '^[[:space:]]*net\.ipv4\.ip_forward[[:space:]]*=[[:space:]]*1' \
           /etc/sysctl.conf /etc/sysctl.d/ >/dev/null 2>&1; then
        echo "not yet: ip_forward=1 isn't persisted — add it under /etc/sysctl.d/"
        echo "         (e.g. /etc/sysctl.d/k8s.conf) so it survives a reboot."
        fail=1
      fi
      if ! grep -rhsE '^[[:space:]]*net\.bridge\.bridge-nf-call-iptables[[:space:]]*=[[:space:]]*1' \
           /etc/sysctl.conf /etc/sysctl.d/ >/dev/null 2>&1; then
        echo "not yet: bridge-nf-call-iptables=1 isn't persisted under /etc/sysctl.d/."
        fail=1
      fi

      [ "$fail" -eq 0 ] || exit 1

      echo "PASS — ip_forward and bridge-nf-call-iptables are 1, and all the"
      echo "prerequisites are persisted under sysctl.d to survive a reboot."
      echo
      /usr/sbin/sysctl net.ipv4.ip_forward net.bridge.bridge-nf-call-iptables 2>/dev/null || true
---
