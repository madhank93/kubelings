#!/bin/sh
set -eu
kubectl -n kubelings create configmap quick-check --from-literal=q1=a --from-literal=q2=b --from-literal=q3=c --dry-run=client -o yaml | kubectl apply -f -
