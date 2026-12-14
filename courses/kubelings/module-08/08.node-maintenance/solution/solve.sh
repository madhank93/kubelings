#!/bin/sh
set -eu
NODE=$(kubectl -n kubelings get cm maintenance-target -o jsonpath='{.data.node}')
kubectl cordon "$NODE"
kubectl drain "$NODE" --ignore-daemonsets --delete-emptydir-data --timeout=120s
kubectl label node "$NODE" kubelings.dev/maintenance-done=true --overwrite
kubectl uncordon "$NODE"
kubectl -n kubelings rollout status deploy/orders-batch --timeout=120s
