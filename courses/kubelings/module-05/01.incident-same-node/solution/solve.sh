#!/bin/sh
set -eu
kubectl -n kubelings patch deploy website --type=json \
  -p '[{"op":"remove","path":"/spec/template/spec/nodeSelector"}]'
kubectl -n kubelings patch deploy website --type=strategic -p '
spec:
  template:
    spec:
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: ScheduleAnyway
          labelSelector:
            matchLabels: {app: website}
'
kubectl -n kubelings rollout status deploy/website --timeout=120s
