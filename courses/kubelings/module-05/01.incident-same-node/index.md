---
kind: lesson
title: 'Incident replay — all replicas on the failing node (Moonlight)'
description: |
  Replay of Moonlight's cited outage: every pod of the website landed on the
  same host — the one that then failed. 100% traffic loss with "redundant"
  replicas. Spread them so one node can never again take the whole service down.
name: incident-same-node
slug: incident-same-node
source: https://updates.moonlightwork.com/outage-post-mortem-87370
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
      # Pin all replicas to one node — recreating Moonlight's pre-incident state.
      TARGET=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')
      kubectl apply -n "$NS" -f - <<YAML
      apiVersion: apps/v1
      kind: Deployment
      metadata:
        name: website
      spec:
        replicas: 3
        selector:
          matchLabels: {app: website}
        template:
          metadata:
            labels: {app: website}
          spec:
            # BUG: hard pin. "It was fast on that node," someone said, months ago.
            nodeSelector:
              kubernetes.io/hostname: $TARGET
            containers:
              - name: web
                image: nginx:1.27-alpine
                resources:
                  requests: {cpu: 10m, memory: 32Mi}
                  limits: {memory: 128Mi}
      YAML
      kubectl -n "$NS" rollout status deploy/website --timeout=180s
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    run: |
      NS=kubelings
      desired=$(kubectl -n "$NS" get deploy website -o jsonpath='{.spec.replicas}' 2>/dev/null)
      avail=$(kubectl -n "$NS" get deploy website -o jsonpath='{.status.availableReplicas}' 2>/dev/null)
      if [ -z "$desired" ] || [ "${avail:-0}" -lt "$desired" ]; then
        echo "not yet: website not fully Available (${avail:-0}/${desired:-?})"; exit 1
      fi
      pin=$(kubectl -n "$NS" get deploy website -o jsonpath='{.spec.template.spec.nodeSelector}' 2>/dev/null)
      if [ -n "$pin" ]; then
        echo "not yet: website still carries a nodeSelector pin ($pin) — remove it"; exit 1
      fi
      tsc=$(kubectl -n "$NS" get deploy website -o jsonpath='{.spec.template.spec.topologySpreadConstraints[*].topologyKey}' 2>/dev/null)
      anti=$(kubectl -n "$NS" get deploy website -o jsonpath='{.spec.template.spec.affinity.podAntiAffinity}' 2>/dev/null)
      case " $tsc $anti " in
        *kubernetes.io/hostname*) ;;
        *) echo "not yet: no spreading declared — add a topologySpreadConstraint (or podAntiAffinity) on kubernetes.io/hostname"; exit 1;;
      esac
      nodes=$(kubectl -n "$NS" get pods -l app=website \
        -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' 2>/dev/null | sort -u | grep -c . || true)
      echo "PASS — pin gone, spreading declared, fully Available ($desired replicas on $nodes node(s))."
      echo "       On this one-node lab they still share a host; on a real cluster the same"
      echo "       spec spreads them, and one host failure no longer kills everything."
---
