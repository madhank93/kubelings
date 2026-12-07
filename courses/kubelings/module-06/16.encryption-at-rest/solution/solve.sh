#!/bin/sh
set -eu
mkdir -p /etc/rancher/k3s/config.yaml.d
echo 'secrets-encryption: true' >/etc/rancher/k3s/config.yaml.d/40-secrets-encryption.yaml
systemctl restart k3s
for _ in $(seq 60); do
  kubectl --request-timeout=5s get --raw=/readyz >/dev/null 2>&1 && break
  sleep 2
done
kubectl -n kubelings get secrets -o json | kubectl replace -f - >/dev/null
