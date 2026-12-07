kubectl -n argocd patch application guestbook --type=merge \
  -p '{"spec":{"source":{"path":"guestbook"}}}'
for _ in $(seq 60); do kubectl -n kubelings get deploy guestbook-ui >/dev/null 2>&1 && break; sleep 3; done
kubectl -n kubelings wait deploy/guestbook-ui --for=condition=Available --timeout=180s
kubectl -n argocd get application guestbook
