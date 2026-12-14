#!/bin/sh
set -eu
kubectl -n kubelings patch deploy sessions --type=strategic -p '
spec:
  template:
    spec:
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: ScheduleAnyway
          labelSelector:
            matchLabels: {app: sessions}
'
kubectl -n kubelings rollout status deploy/sessions --timeout=180s
