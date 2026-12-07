#!/bin/sh
set -eu
systemctl stop k3s
etcdutl defrag --data-dir /var/lib/rancher/k3s/server/db/etcd
# The default quota (2 GiB) is the sane value here.
rm -f /etc/rancher/k3s/config.yaml.d/60-etcd-quota.yaml
systemctl start k3s
for _ in $(seq 60); do
  kubectl --request-timeout=5s get --raw=/readyz >/dev/null 2>&1 && exit 0
  sleep 2
done
exit 1
