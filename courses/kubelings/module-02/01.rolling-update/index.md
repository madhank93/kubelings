---
kind: lesson
title: 'Fix the Rolling Update: unsafe maxSurge/maxUnavailable'
description: |
  A web Deployment ships every release with a full outage — its rollout strategy
  tears down all pods at once and never surges new ones. Fix the rolling update
  strategy so deploys stay available, then confirm the Deployment is healthy.
name: rolling-update
slug: rolling-update
createdAt: "2026-06-30"
playground:
  name: k8s-omni
tasks:
  init_scenario:
    init: true
    machine: cplane-01
    user: root
    timeout_seconds: 240
    run: |
      set -euo pipefail
      NS=kubelings
      # Undo node state other lessons plant (cordons, taints, labels). A tainted
      # node keeps pods Pending, and NoExecute also stalls the namespace delete.
      for n in $(kubectl get nodes -o name); do
        kubectl uncordon "${n#node/}" >/dev/null
        kubectl taint node "${n#node/}" dedicated- >/dev/null 2>&1 || true
        kubectl taint node "${n#node/}" kubelings/maintenance- >/dev/null 2>&1 || true
        kubectl label node "${n#node/}" kubelings/rack- kubelings.dev/maintenance-done- >/dev/null
      done
      # Start from an empty namespace: setup also runs on a lab that already ran it.
      kubectl delete namespace "$NS" --ignore-not-found --timeout=120s >/dev/null
      kubectl create namespace "$NS"
      kubectl -n "$NS" wait --for=create serviceaccount/default --timeout=30s >/dev/null
      kubectl apply -n "$NS" -f - <<'YAML'
      apiVersion: apps/v1
      kind: Deployment
      metadata:
        name: web
        labels: {app: web}
      spec:
        replicas: 3
        strategy:
          type: RollingUpdate
          rollingUpdate:
            maxSurge: 0            # BUG: cannot add a new pod before removing old
            maxUnavailable: 100%   # BUG: allows every pod down at once -> outage
        selector:
          matchLabels: {app: web}
        template:
          metadata:
            labels: {app: web}
          spec:
            containers:
              - name: web
                image: ghcr.io/iximiuz/labs/nginx:alpine
                ports: [{containerPort: 80}]
                readinessProbe:
                  httpGet: {path: /, port: 80}
                  initialDelaySeconds: 1
                  periodSeconds: 2
      YAML
      kubectl -n "$NS" rollout status deploy/web --timeout=120s
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    run: |
      NS=kubelings
      surge=$(kubectl -n "$NS" get deploy web -o jsonpath='{.spec.strategy.rollingUpdate.maxSurge}')
      unavail=$(kubectl -n "$NS" get deploy web -o jsonpath='{.spec.strategy.rollingUpdate.maxUnavailable}')
      if [ "$surge" = "0" ] || [ "$surge" = "0%" ]; then
        echo "not yet: maxSurge is $surge — rollout can never add a new pod"; exit 1
      fi
      if [ "$unavail" = "100%" ]; then
        echo "not yet: maxUnavailable is 100% — a deploy can take every pod down at once"; exit 1
      fi
      desired=$(kubectl -n "$NS" get deploy web -o jsonpath='{.spec.replicas}')
      avail=$(kubectl -n "$NS" get deploy web -o jsonpath='{.status.availableReplicas}')
      if [ -z "$desired" ] || [ "${avail:-0}" -lt "$desired" ]; then
        echo "not yet: web Deployment not fully available (${avail:-0}/$desired)"; exit 1
      fi
      echo "PASS — rolling update is safe (maxSurge=$surge, maxUnavailable=$unavail) and web is healthy."
---
