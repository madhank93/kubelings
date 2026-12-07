---
kind: lesson
title: 'ImagePullBackOff: the tag that never existed'
description: |
  A hotfix deploy is stuck — pods sit in ImagePullBackOff and the rollout never
  completes. The registry is fine. The image is fine. The tag is not. Learn to
  read pull errors and roll the Deployment back to health.
name: imagepull-backoff
slug: imagepull-backoff
createdAt: "2026-07-07"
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
        name: frontend
      spec:
        replicas: 2
        selector:
          matchLabels: {app: frontend}
        template:
          metadata:
            labels: {app: frontend}
          spec:
            containers:
              - name: frontend
                # BUG: this tag does not exist — someone fat-fingered the hotfix version.
                image: nginx:1.27.9999-alpine
                ports: [{containerPort: 80}]
                resources:
                  requests: {cpu: 10m, memory: 32Mi}
                  limits: {memory: 128Mi}
      YAML
      sleep 5 || true
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    run: |
      NS=kubelings
      desired=$(kubectl -n "$NS" get deploy frontend -o jsonpath='{.spec.replicas}' 2>/dev/null)
      avail=$(kubectl -n "$NS" get deploy frontend -o jsonpath='{.status.availableReplicas}' 2>/dev/null)
      if [ -z "$desired" ] || [ "${avail:-0}" -lt "$desired" ]; then
        echo "not yet: frontend not Available (${avail:-0}/${desired:-?}) — check the image events"; exit 1
      fi
      # A replaced ReplicaSet's pods linger while terminating; wait them out first.
      old=$(kubectl -n "$NS" get pods -l 'app=frontend' -o jsonpath='{.items[?(@.metadata.deletionTimestamp)].metadata.name}' 2>/dev/null)
      [ -z "$old" ] || kubectl -n "$NS" wait --for=delete pod $old --timeout=40s >/dev/null 2>&1
      bad=$(kubectl -n "$NS" get pods -l app=frontend \
        -o jsonpath='{range .items[*]}{.status.containerStatuses[*].state.waiting.reason}{"\n"}{end}' 2>/dev/null \
        | grep -cE 'ImagePull|ErrImage' || true)
      if [ "${bad:-0}" -gt 0 ]; then
        echo "not yet: some frontend pods still can't pull their image"; exit 1
      fi
      echo "PASS — frontend is pulling a real image and serving. Tags are immutable promises; typos aren't."
---
