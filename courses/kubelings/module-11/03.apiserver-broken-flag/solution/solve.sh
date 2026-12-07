#!/bin/sh
set -eu
# The drop-in carries nothing but the bad flag, so the whole file goes.
grep -rls 'kubelings-invalid-flag' /etc/rancher/k3s/ | xargs -r rm -f
systemctl restart k3s
for _ in $(seq 60); do
  kubectl --request-timeout=5s get --raw=/readyz >/dev/null 2>&1 && exit 0
  sleep 2
done
exit 1
