cat > /tmp/web.yaml <<'YAML'
apiVersion: v1
kind: Pod
metadata:
  name: web
  namespace: kubelings
  labels:
    app: web
    tier: frontend
spec:
  containers:
    - name: web
      image: nginx:1.27-alpine
      ports:
        - containerPort: 80
      resources:
        limits:
          memory: 128Mi
YAML
kubectl apply -f /tmp/web.yaml
kubectl -n kubelings wait --for=condition=Ready pod/web --timeout=120s
