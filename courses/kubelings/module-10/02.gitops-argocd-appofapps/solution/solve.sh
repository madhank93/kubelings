kubectl -n argocd patch application shop-frontend --type=merge \
  -p '{"spec":{"source":{"targetRevision":"HEAD"}}}'
for ns in shop-backend shop-frontend shop-reports; do
  for _ in $(seq 60); do [ -n "$(kubectl -n $ns get deploy -o name 2>/dev/null)" ] && break; sleep 3; done
  kubectl -n $ns wait deploy --all --for=condition=Available --timeout=180s
done
kubectl -n argocd get applications
