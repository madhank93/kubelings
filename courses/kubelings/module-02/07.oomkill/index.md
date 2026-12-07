---
kind: lesson
title: 'OOMKilled CrashLoop: right-size the memory limit'
description: |
  A cache Deployment is stuck in CrashLoopBackOff — every pod is OOMKilled
  seconds after start. Diagnose the resource misconfiguration and give the
  workload enough memory to run.
name: oomkill
slug: oomkill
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
      # Workload needs ~50Mi but its limit is 20Mi -> OOMKilled on startup.
      kubectl apply -n "$NS" -f - <<'YAML'
      apiVersion: apps/v1
      kind: Deployment
      metadata:
        name: cache
      spec:
        replicas: 1
        selector:
          matchLabels: {app: cache}
        template:
          metadata:
            labels: {app: cache}
          spec:
            containers:
              - name: cache
                image: polinux/stress
                command: ["stress"]
                args: ["--vm","1","--vm-bytes","50M","--vm-hang","1","-t","3600"]
                resources:
                  requests: {memory: "16Mi"}
                  limits:   {memory: "20Mi"}   # BUG: far below the ~50Mi needed
      YAML
      # Don't wait for rollout — it will be crashlooping by design.
      sleep 5 || true
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    run: |
      NS=kubelings
      desired=$(kubectl -n "$NS" get deploy cache -o jsonpath='{.spec.replicas}' 2>/dev/null)
      avail=$(kubectl -n "$NS" get deploy cache -o jsonpath='{.status.availableReplicas}' 2>/dev/null)
      if [ -z "$desired" ] || [ "${avail:-0}" -lt "$desired" ]; then
        echo "not yet: cache Deployment not Available (${avail:-0}/${desired:-?}) — still OOMKilled?"; exit 1
      fi
      # A replaced ReplicaSet's pods linger while terminating; wait them out first.
      old=$(kubectl -n "$NS" get pods -l 'app=cache' -o jsonpath='{.items[?(@.metadata.deletionTimestamp)].metadata.name}' 2>/dev/null)
      [ -z "$old" ] || kubectl -n "$NS" wait --for=delete pod $old --timeout=40s >/dev/null 2>&1
      lim=$(kubectl -n "$NS" get pods -l app=cache \
        -o jsonpath='{range .items[*]}{.spec.containers[0].resources.limits.memory}{"\n"}{end}' 2>/dev/null)
      if [ -z "$lim" ] || grep -qx "" <<<"$lim"; then
        echo "not yet: cache pods must declare a memory limit"; exit 1
      fi
      restarts=$(kubectl -n "$NS" get pods -l app=cache \
        -o jsonpath='{range .items[*]}{.status.containerStatuses[*].restartCount}{"\n"}{end}' 2>/dev/null \
        | awk '{s+=$1} END{print s+0}')
      if [ "${restarts:-0}" -gt 2 ]; then
        echo "not yet: cache pods are still restarting (total=$restarts) — likely still OOM"; exit 1
      fi
      echo "PASS — cache is running steadily with a memory limit large enough for the workload."
---
