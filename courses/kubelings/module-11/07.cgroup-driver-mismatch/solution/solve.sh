#!/bin/sh
set -eu
rm -f /var/lib/rancher/k3s/agent/etc/containerd/config.toml.tmpl
grep -rls 'cgroup-driver=cgroupfs' /etc/rancher/k3s/ | xargs -r rm -f
systemctl restart k3s
for _ in $(seq 60); do
  [ "$(kubectl --request-timeout=5s get nodes -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)" = True ] && exit 0
  sleep 2
done
exit 1
