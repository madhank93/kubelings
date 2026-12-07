---
kind: lesson
title: 'CronJob Pileup: fix the concurrencyPolicy'
description: |
  A every-minute CronJob runs longer than a minute, so overlapping runs stack up
  and exhaust resources. Configure the CronJob so a new run never starts while the
  previous one is still going.
name: cronjobs
slug: cronjobs
createdAt: "2026-06-30"
playground:
  name: k8s-omni
tasks:
  init_scenario:
    init: true
    machine: cplane-01
    user: root
    timeout_seconds: 120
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
      apiVersion: batch/v1
      kind: CronJob
      metadata:
        name: report
      spec:
        schedule: "* * * * *"        # every minute
        concurrencyPolicy: Allow     # BUG: overlapping runs pile up
        jobTemplate:
          spec:
            template:
              spec:
                restartPolicy: Never
                containers:
                  - name: report
                    image: ghcr.io/iximiuz/labs/busybox:latest
                    # Runs ~90s — longer than the 60s schedule interval.
                    command: ["sh","-c","echo working; sleep 90"]
      YAML
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    run: |
      NS=kubelings
      kubectl -n "$NS" get cronjob report >/dev/null 2>&1 || {
        echo "not yet: no CronJob 'report' in $NS"; exit 1; }
      pol=$(kubectl -n "$NS" get cronjob report -o jsonpath='{.spec.concurrencyPolicy}')
      if [ "$pol" = "Forbid" ] || [ "$pol" = "Replace" ]; then
        echo "PASS — concurrencyPolicy is '$pol'; overlapping runs can no longer pile up."
        exit 0
      fi
      echo "not yet: concurrencyPolicy is '$pol' — overlapping runs still stack up."
      echo "Use 'Forbid' (skip new run while one is active) or 'Replace'."
      exit 1
---
