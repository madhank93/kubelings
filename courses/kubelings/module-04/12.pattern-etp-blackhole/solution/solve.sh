#!/bin/sh
set -eu
kubectl -n kubelings patch deploy checkout --type=json \
  -p '[{"op":"remove","path":"/spec/template/spec/nodeSelector"}]'
kubectl -n kubelings patch deploy checkout --type=strategic -p '
spec:
  template:
    spec:
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: ScheduleAnyway
          labelSelector:
            matchLabels: {app: checkout}
'
kubectl -n kubelings rollout status deploy/checkout --timeout=120s
