kubectl apply -f - <<'EOF'
apiVersion: pkg.crossplane.io/v1
kind: Provider
metadata:
  name: provider-nop
spec:
  package: xpkg.crossplane.io/crossplane-contrib/provider-nop:v0.5.0
EOF
kubectl wait providers.pkg.crossplane.io/provider-nop --for=condition=Healthy --timeout=180s
kubectl -n kubelings wait xdatabase/orders-db --for=condition=Ready --timeout=120s
