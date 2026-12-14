set -e
# Images rot: take the first candidate that scans clean today.
IMG=
for c in nginx:1.29-alpine-slim nginx:1.29-alpine nginx:alpine-slim nginx:alpine nginx:mainline-alpine-slim nginx:stable-alpine-slim; do
  if trivy image --quiet --severity CRITICAL --exit-code 1 "$c" >/dev/null 2>&1; then IMG=$c; break; fi
  echo "$c: CRITICAL findings, next"
done
[ -n "$IMG" ] || { echo "no clean candidate"; exit 1; }
echo "clean: $IMG"
kubectl -n kubelings set image deploy/legacy-api legacy-api="$IMG"
kubectl -n kubelings rollout status deploy/legacy-api --timeout=120s
DIGEST=$(kubectl -n kubelings get pods -l app=legacy-api --sort-by=.metadata.creationTimestamp \
  -o jsonpath='{range .items[*]}{.status.containerStatuses[0].imageID}{"\n"}{end}' \
  | tail -1 | sed 's|^docker.io/library/||')
kubectl -n kubelings set image deploy/legacy-api legacy-api="$DIGEST"
kubectl -n kubelings rollout status deploy/legacy-api --timeout=120s
