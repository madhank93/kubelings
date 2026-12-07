set -eu
NS=kubelings
kubectl -n $NS patch configmap cells-config --type=merge -p '{"data":{"regions":"eu us ap"}}'
kubectl -n $NS get configmap cells-reconciler -o jsonpath='{.data.run\.sh}' > /tmp/run.sh
# insert the fail-closed guard right before the apply
awk '/kubectl -n "\$NS" apply/ && !g {
  print "want=$(printf \"%s\\n\" $regions | grep -c . || true)"
  print "have=$(grep -c \"^kind: Service\" \"$rendered\" || true)"
  print "if [ \"$want\" -lt 3 ] || [ \"$have\" -lt \"$want\" ]; then"
  print "  echo \"refusing to reconcile: rendered $have Services for $want regions\" >&2"
  print "  exit 1"
  print "fi"
  g=1 } {print}' /tmp/run.sh > /tmp/run.new
kubectl -n $NS create configmap cells-reconciler --from-file=run.sh=/tmp/run.new --dry-run=client -o yaml | kubectl -n $NS replace -f -
NS=$NS CONFIG_CM=cells-config sh /tmp/run.new
kubectl -n $NS get svc -l app.kubernetes.io/managed-by=cells
