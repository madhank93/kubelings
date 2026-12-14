[ -n "${KUBECONFIG:-}" ] || [ -s "${HOME:-/root}/.kube/config" ] || export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
helm rollback orders 1 -n kubelings --wait --timeout 90s
helm upgrade orders /tmp/kubelings-charts/orders -n kubelings \
  --set replicaCount=2 --set image.tag=1.36 --wait --timeout 120s
helm history orders -n kubelings
