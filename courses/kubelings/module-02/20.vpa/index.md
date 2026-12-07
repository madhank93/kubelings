---
kind: lesson
title: 'VPA: the recommender that watched the wrong app'
description: |
  Right-sizing by hand (like the oomkill lesson) doesn't scale past a few
  services — the Vertical Pod Autoscaler watches real usage and recommends
  requests. This cluster's VPA has watched for days and recommended
  nothing: its targetRef names a Deployment that doesn't exist. Point it
  at the real workload and read your first recommendation.
name: vpa
slug: vpa
createdAt: "2026-07-14"
playground:
  name: k8s-omni
tasks:
  init_scenario:
    init: true
    machine: cplane-01
    user: root
    timeout_seconds: 600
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
      # Metrics pipeline first: the recommender is blind without it.
      # Clusters that ship metrics-server (k3s does) keep their own.
      if ! kubectl -n kube-system get deploy metrics-server >/dev/null 2>&1; then
        kubectl apply --server-side --force-conflicts -f \
          https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.8.0/components.yaml
        # Lab-only: kubelets here use self-signed serving certs.
        kubectl -n kube-system patch deploy metrics-server --type=json -p '[
          {"op": "add", "path": "/spec/template/spec/containers/0/args/-",
           "value": "--kubelet-insecure-tls"}
        ]'
      fi
      # Wait for Available, not rollout status: right after a lab boots, k3s's
      # metrics-server can carry a stale ProgressDeadlineExceeded, which makes
      # rollout status fail at once even though its pod is coming up.
      kubectl -n kube-system wait deploy/metrics-server --for=condition=Available --timeout=180s
      # VPA, pinned release manifests — recommender only (no updater, no
      # admission webhook: recommendations without any pod mutation).
      # Installed once per lab: a re-run reuses it rather than re-downloading,
      # and the fetch retries transient download errors.
      if ! kubectl get crd verticalpodautoscalers.autoscaling.k8s.io >/dev/null 2>&1 \
         || ! kubectl -n kube-system get deploy vpa-recommender >/dev/null 2>&1; then
        VPA_TAG=vertical-pod-autoscaler-1.7.0
        BASE="https://raw.githubusercontent.com/kubernetes/autoscaler/${VPA_TAG}/vertical-pod-autoscaler/deploy"
        for f in vpa-v1-crd-gen.yaml vpa-rbac.yaml recommender-deployment.yaml; do
          curl -fsSL --retry 5 --retry-all-errors --retry-delay 3 "$BASE/$f" \
            | kubectl apply --server-side --force-conflicts -f -
        done
      fi
      # Its image is not preloaded, and a first pull can take minutes.
      kubectl -n kube-system wait deploy/vpa-recommender --for=condition=Available --timeout=420s
      # A workload with real, measurable usage: a modest CPU burner.
      kubectl apply -n "$NS" -f - <<'YAML'
      apiVersion: apps/v1
      kind: Deployment
      metadata:
        name: billing-api
        labels: {app: billing-api}
      spec:
        replicas: 1
        selector:
          matchLabels: {app: billing-api}
        template:
          metadata:
            labels: {app: billing-api}
          spec:
            containers:
              - name: billing-api
                image: busybox:1.36
                # ~constant low CPU: spin a little, sleep a little.
                command: ["sh", "-c", "while true; do i=0; while [ $i -lt 20000 ]; do i=$((i+1)); done; sleep 0.2; done"]
                resources:
                  requests: {cpu: 500m, memory: 256Mi}
                  limits: {cpu: "1", memory: 512Mi}
      ---
      apiVersion: autoscaling.k8s.io/v1
      kind: VerticalPodAutoscaler
      metadata:
        name: billing-api
      spec:
        targetRef:
          apiVersion: apps/v1
          kind: Deployment
          # BUG: the service was renamed billing -> billing-api months ago;
          # the VPA still watches the ghost.
          name: billing
        updatePolicy:
          updateMode: "Off"
      YAML
      kubectl -n "$NS" rollout status deploy/billing-api --timeout=120s
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    timeout_seconds: 300
    run: |
      NS=kubelings
      if ! kubectl -n "$NS" get vpa billing-api >/dev/null 2>&1; then
        echo "not yet: VPA billing-api is gone — fix its targetRef, don't delete it"; exit 1
      fi
      target=$(kubectl -n "$NS" get vpa billing-api -o jsonpath='{.spec.targetRef.name}')
      if [ "$target" != "billing-api" ]; then
        echo "not yet: VPA still targets Deployment '$target' — which Deployment actually exists here?"; exit 1
      fi
      rec=$(kubectl -n "$NS" get vpa billing-api -o jsonpath='{.status.recommendation.containerRecommendations[0].target}' 2>/dev/null)
      if [ -z "$rec" ]; then
        echo "not yet: no recommendation yet — the recommender runs every minute; check it sees the target (kubectl -n kube-system logs deploy/vpa-recommender) and re-verify shortly"; exit 1
      fi
      echo "PASS — the recommender watched real usage and wrote its verdict: $rec. Compare that to the 500m the template requests."
---
