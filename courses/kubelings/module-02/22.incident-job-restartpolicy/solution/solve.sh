kubectl -n kubelings delete job search-reindex --wait=true
kubectl -n kubelings apply -f - <<'YAML'
apiVersion: batch/v1
kind: Job
metadata:
  name: search-reindex
  labels: {app: search}
spec:
  backoffLimit: 2
  activeDeadlineSeconds: 120
  ttlSecondsAfterFinished: 300
  template:
    metadata:
      labels: {app: search, role: reindex}
    spec:
      restartPolicy: Never
      containers:
        - name: reindex
          image: busybox:1.36
          command: ["sh","-c",'echo "reindexing search corpus…"; sleep 3; echo "FATAL: corrupt document 41c9"; exit 1']
          resources:
            requests: {cpu: 100m, memory: 32Mi}
            limits:   {cpu: 500m, memory: 128Mi}
YAML
kubectl -n kubelings wait --for=condition=Failed job/search-reindex --timeout=150s
