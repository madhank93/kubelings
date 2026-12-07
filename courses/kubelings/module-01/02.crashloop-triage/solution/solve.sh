kubectl -n kubelings set env deploy/orders APP_MODE=production
kubectl -n kubelings rollout status deploy/orders --timeout=180s
