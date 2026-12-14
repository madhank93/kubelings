#!/bin/sh
set -eu
# The drop-in carries nothing but the bad flag, so the whole file goes.
grep -rls 'kubelings-nonexistent-flag' /etc/rancher/k3s/ | xargs -r rm -f
systemctl restart k3s
for _ in $(seq 60); do
  [ "$(kubectl --request-timeout=5s get nodes -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)" = True ] && exit 0
  sleep 2
done
exit 1
