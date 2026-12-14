#!/bin/sh
set -eu
old=$(kubectl -n kube-system get lease kube-scheduler -o jsonpath='{.spec.holderIdentity}')
systemctl restart k3s
for _ in $(seq 60); do
  now=$(kubectl -n kube-system get lease kube-scheduler -o jsonpath='{.spec.holderIdentity}' 2>/dev/null || true)
  [ -n "$now" ] && [ "$now" != "$old" ] && exit 0
  sleep 2
done
exit 1
