NS=kubelings
# pod specs are immutable: delete and recreate with the fixes
kubectl -n $NS delete pod orders-logs orders-checkout orders-metrics --wait=true
kubectl apply -n $NS -f - <<'YAML'
# ── 1. SIDECAR: app writes logs, forwarder ships them ──────────────
apiVersion: v1
kind: Pod
metadata:
  name: orders-logs
  labels: {app: orders-logs, pattern: sidecar}
spec:
  containers:
    - name: app
      image: busybox:1.36
      command: ["sh", "-c", "while true; do echo \"$(date -Iseconds) order shipped id=$RANDOM\" >> /var/log/app/app.log; sleep 2; done"]
      volumeMounts:
        - {name: logs, mountPath: /var/log/app}
      resources:
        requests: {cpu: 10m, memory: 16Mi}
        limits: {memory: 64Mi}
    - name: log-forwarder
      image: busybox:1.36
      command: ["sh", "-c", "tail -F /var/log/app/app.log"]
      volumeMounts:
        - {name: logs, mountPath: /var/log/app}
      resources:
        requests: {cpu: 10m, memory: 16Mi}
        limits: {memory: 64Mi}
  volumes:
    - name: logs
      emptyDir: {}
---
apiVersion: v1
kind: Pod
metadata:
  name: orders-checkout
  labels: {app: orders-checkout, pattern: ambassador}
spec:
  containers:
    - name: app
      image: busybox:1.36
      command: ["sh", "-c", "while true; do sleep 30; done"]
      resources:
        requests: {cpu: 10m, memory: 16Mi}
        limits: {memory: 64Mi}
    - name: ambassador
      image: alpine/socat:1.8.0.0
      args: ["TCP-LISTEN:8000,fork,reuseaddr", "TCP:payments:80"]
      resources:
        requests: {cpu: 10m, memory: 16Mi}
        limits: {memory: 64Mi}
---
# ── 3. ADAPTER: legacy metrics in, Prometheus format out ───────────
apiVersion: v1
kind: Pod
metadata:
  name: orders-metrics
  labels: {app: orders-metrics, pattern: adapter}
spec:
  containers:
    - name: app
      image: busybox:1.36
      command: ["sh", "-c", "i=0; while true; do i=$((i+1)); echo \"legacy|orders_processed|$i\" >> /shared/metrics.log; sleep 2; done"]
      volumeMounts:
        - {name: shared, mountPath: /shared}
      resources:
        requests: {cpu: 10m, memory: 16Mi}
        limits: {memory: 64Mi}
    - name: adapter
      image: busybox:1.36
      command: ["sh", "-c", "while true; do if [ -f /shared/metrics.log ]; then awk -F'|' '{print \"orders_processed_total \" $3}' /shared/metrics.log | tail -1 > /shared/metrics.prom; fi; sleep 2; done"]
      volumeMounts:
        - {name: shared, mountPath: /shared}
      resources:
        requests: {cpu: 10m, memory: 16Mi}
        limits: {memory: 64Mi}
  volumes:
    - name: shared
      emptyDir: {}
YAML
kubectl -n $NS wait --for=condition=Ready pod/orders-logs pod/orders-checkout pod/orders-metrics --timeout=120s
