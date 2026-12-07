#!/bin/sh
set -eu
k3s etcd-snapshot save --name drill --dir /backup
kubectl -n kubelings delete configmap treasure
snap=$(ls -t /backup/drill-* | head -1)
# The reset must run with the service's own --node-ip, or the restored etcd
# member advertises a different peer address than the server expects.
nodeip=$(systemctl cat k3s | grep -o -- '--node-ip=[^ ]*')
systemctl stop k3s
k3s server --cluster-reset --cluster-reset-restore-path="$snap" "$nodeip"
systemctl start k3s
for _ in $(seq 60); do
  kubectl --request-timeout=5s -n kubelings get configmap treasure >/dev/null 2>&1 && exit 0
  sleep 2
done
exit 1
