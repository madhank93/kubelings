kubectl -n kubelings patch deploy wiki --type=json -p '[
  {"op":"remove","path":"/spec/template/spec/affinity"},
  {"op":"replace","path":"/spec/strategy","value":{"type":"Recreate"}}
]'
kubectl -n kubelings rollout status deploy/wiki --timeout=180s
