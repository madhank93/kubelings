#!/bin/sh
set -eu
kubectl delete priorityclass tier-critical tier-batch
kubectl apply -f - <<'YAML'
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata: {name: tier-critical}
value: 100000
preemptionPolicy: PreemptLowerPriority
description: "revenue-critical services"
---
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata: {name: tier-batch}
value: 1000
preemptionPolicy: Never
description: "batch — waits, never evicts"
YAML
kubectl -n kubelings rollout restart deploy checkout reindex
kubectl -n kubelings rollout status deploy/checkout --timeout=120s
kubectl -n kubelings rollout status deploy/reindex --timeout=120s
