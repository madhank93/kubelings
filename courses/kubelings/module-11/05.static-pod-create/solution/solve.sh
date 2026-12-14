#!/bin/sh
set -eu
cat >/var/lib/rancher/k3s/agent/pod-manifests/web.yaml <<'Y'
apiVersion: v1
kind: Pod
metadata:
  name: web
  namespace: default
spec:
  containers:
  - name: web
    image: docker.io/rancher/mirrored-pause:3.10.2
Y
NODE=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')
for _ in $(seq 60); do
  [ "$(kubectl -n default get pod "web-$NODE" -o jsonpath='{.status.phase}' 2>/dev/null)" = Running ] && exit 0
  sleep 2
done
exit 1
