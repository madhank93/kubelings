---
kind: lesson
title: 'cgroup driver mismatch: kubelet and containerd disagree'
description: |
  A node's kubelet and its container runtime are set to different cgroup drivers
  — the single most common node install gotcha. It's a latent fault: the node
  can look Ready while its pods' cgroups are managed behind systemd's back,
  which is unsupported and bites under memory pressure. You'll detect the
  disagreement by reading both configs, find out which one actually wins, and
  align them to systemd, the correct driver on a systemd host.
name: cgroup-driver-mismatch
slug: cgroup-driver-mismatch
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
      C=/var/lib/rancher/k3s/agent/etc/containerd
      K=/etc/rancher/k3s/config.yaml.d/40-kubelet-cgroup.yaml

      # The lab terminal runs as learner; this is how it gets root on the node.
      echo 'root:kubelings' | /usr/sbin/chpasswd

      # tmpfiles runs before k3s at boot, so a reboot clears the change.
      printf 'r %s\nr %s\n' "$C/config.toml.tmpl" "$K" >/etc/tmpfiles.d/kubelings-cgroup-driver.conf

      # The kubelet's config says systemd...
      mkdir -p "$(dirname "$K")"
      cat >"$K" <<'EOF'
      # Node baseline, change ticket OPS-5203.
      kubelet-arg+:
        - cgroup-driver=systemd
      EOF
      # ...while a containerd template moves runc to cgroupfs. k3s renders
      # config.toml from the template on every start; the last render is the base.
      sed 's/SystemdCgroup = true/SystemdCgroup = false/' "$C/config.toml" >"$C/config.toml.tmpl"
      systemctl restart k3s
      for _ in $(seq 60); do
        kubectl --request-timeout=5s get --raw=/readyz >/dev/null 2>&1 && break
        sleep 2
      done

      echo "This node's kubelet and containerd were configured separately:"
      echo "    kubelet:    cgroup-driver=systemd   ($K)"
      echo "    containerd: SystemdCgroup = false   ($C/config.toml.tmpl)"
      echo "The node still looks Ready. Find out which driver the kubelet actually"
      echo "uses, then align BOTH to systemd (correct on a systemd host)."
      echo
      echo "As root (su -, password: kubelings):"
      echo "    journalctl -u k3s --no-pager | grep -i 'cgroup driver'"
      echo "    crictl info | grep -i systemdcgroup"
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    user: root
    timeout_seconds: 120
    run: |
      if grep -rqs 'cgroup-driver=cgroupfs' /etc/rancher/k3s/; then
        echo "not yet: the kubelet is configured for cgroupfs under /etc/rancher/k3s/."
        echo "         Both sides should say systemd on this systemd host."
        exit 1
      fi

      if ! systemctl is-active -q k3s; then
        echo "not yet: k3s isn't running — restart it after fixing the config."
        exit 1
      fi

      cdrv="$(k3s crictl info 2>/dev/null | grep -m1 '"SystemdCgroup"' | sed 's/.*: *//; s/[^a-z]//g')"
      if [ "$cdrv" != "true" ]; then
        echo "not yet: containerd's SystemdCgroup is '${cdrv:-unknown}', not true — it"
        echo "         isn't on systemd, and the kubelet follows the runtime. Fix the"
        echo "         containerd template and restart k3s so both agree on systemd."
        exit 1
      fi

      ready="$(kubectl --request-timeout=5s get nodes \
        -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
      if [ "$ready" != "True" ]; then
        echo "not yet: drivers agree but the node is Ready=${ready:-unknown} — give the"
        echo "         kubelet a few seconds to settle after the restart, then re-check."
        exit 1
      fi

      echo "PASS — kubelet and containerd both use the systemd cgroup driver, and"
      echo "the node is Ready."
      echo
      echo "containerd: SystemdCgroup = $cdrv"
---
