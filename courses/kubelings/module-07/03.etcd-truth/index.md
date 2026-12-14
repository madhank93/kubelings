---
kind: lesson
title: 'etcd: the one source of truth'
description: |
  Every object you have ever created lives as a key in etcd. Write a ConfigMap,
  then find it byte-for-byte inside etcd at /registry/... — and understand why
  "the API server is stateless" and "back up etcd or lose everything" are the
  same fact.
name: etcd-truth
slug: etcd-truth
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
      # Clean slate for the sentinel the learner will create.
      kubectl -n "$NS" delete configmap etcd-proof --ignore-not-found
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    run: |
      NS=kubelings
      val=$(kubectl -n "$NS" get configmap etcd-proof -o jsonpath='{.data.marker}' 2>/dev/null)
      if [ "$val" != "i-was-here" ]; then
        echo "not yet: create ConfigMap 'etcd-proof' in $NS with data key marker=i-was-here, then find it in etcd"; exit 1
      fi
      echo "PASS — the object exists via the API AND (as the unit shows) sits at /registry/configmaps/$NS/etcd-proof in etcd. Same fact, two views."
---
