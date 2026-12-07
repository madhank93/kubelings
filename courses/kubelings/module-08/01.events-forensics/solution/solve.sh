kubectl -n kubelings set resources deploy/analytics-job -c job --requests=cpu=100m,memory=64Mi --limits=memory=128Mi
kubectl -n kubelings rollout status deploy/analytics-job --timeout=180s
