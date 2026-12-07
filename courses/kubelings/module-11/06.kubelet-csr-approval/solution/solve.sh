#!/bin/sh
set -eu
kubectl certificate approve kubelings-node-csr
for _ in $(seq 30); do
  [ -n "$(kubectl get csr kubelings-node-csr -o jsonpath={.status.certificate})" ] && exit 0
  sleep 1
done
exit 1
