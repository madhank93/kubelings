kubectl -n argocd patch application shop-frontend --type=merge \
  -p '{"spec":{"source":{"targetRevision":"HEAD"}}}'
# wait until the whole fleet reads Synced/Healthy
for _ in $(seq 90); do
  bad=$(kubectl -n argocd get applications -o jsonpath='{range .items[*]}{.status.sync.status}/{.status.health.status}{"\n"}{end}' | grep -vc '^Synced/Healthy$')
  [ "$bad" = 0 ] && break; sleep 3
done
kubectl -n argocd get applications
