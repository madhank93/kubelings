#!/bin/sh
set -eu
systemctl stop k3s
k3s certificate rotate
systemctl start k3s
for _ in $(seq 60); do
  kubectl --request-timeout=5s get --raw=/readyz >/dev/null 2>&1 && exit 0
  sleep 2
done
exit 1
