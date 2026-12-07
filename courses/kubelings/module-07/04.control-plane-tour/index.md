---
kind: lesson
title: 'The control-plane tour: request flow, kubelet, leases'
description: |
  A guided walk through the machinery — what happens between "kubectl apply" and
  a running container, how the kubelet turns a PodSpec into containers via the
  CRI, and how leader election keeps one controller-manager in charge. Reading +
  live pokes on this cluster; no single check to pass.
name: control-plane-tour
slug: control-plane-tour
createdAt: "2026-07-07"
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
      # The lab terminal runs as learner; this is how it gets root on the node.
      echo 'root:kubelings' | /usr/sbin/chpasswd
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
      kubectl -n "$NS" delete configmap quick-check --ignore-not-found
  quick_check:
    needs:
      - init_scenario
    machine: cplane-01
    run: |
      NS=kubelings
      if ! kubectl -n "$NS" get configmap quick-check >/dev/null 2>&1; then
        echo "not yet: no ConfigMap 'quick-check' in namespace '$NS'"; exit 1
      fi
      wrong=""
      for kv in q1=a q2=b q3=c; do
        k=${kv%%=*}
        got=$(kubectl -n "$NS" get configmap quick-check -o jsonpath="{.data.$k}" | tr -d ' )' | tr 'A-Z' 'a-z')
        [ "$got" = "${kv#*=}" ] || wrong="$wrong $k"
      done
      if [ -n "$wrong" ]; then
        echo "not yet: re-read the lesson and try again:$wrong"; exit 1
      fi
      echo "PASS — quick check complete."
---
