---
kind: lesson
title: 'static pods: author one by hand, find its mirror'
description: |
  The classic exam task and the mechanism the whole control plane is built on:
  drop a pod manifest into the kubelet's manifest directory on a node and the
  kubelet runs it directly — no scheduler, no API needed to start it — then
  publishes a read-only "mirror" object so the pod shows up in kubectl. You'll
  write one, watch the kubelet pick it up, and confirm the mirror.
name: static-pod-create
slug: static-pod-create
createdAt: "2026-07-23"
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
      MAN=/var/lib/rancher/k3s/agent/pod-manifests/web.yaml
      NODE=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')

      # The lab terminal runs as learner; this is how it gets root on the node.
      echo 'root:kubelings' | /usr/sbin/chpasswd

      # Clean slate: remove any leftover from a previous attempt so the check
      # can't pass on a stale mirror pod.
      rm -f "$MAN"
      kubectl -n default delete pod web "web-$NODE" --ignore-not-found --wait=false >/dev/null

      echo "Task: author a STATIC POD on this node ($NODE)."
      echo
      echo "  * Get root first:           su -     (password: kubelings)"
      echo "  * Write a pod manifest to:  $MAN"
      echo "  * Pod name:                 web"
      echo "  * Namespace:                default"
      echo "  * One container, any image that starts and stays up"
      echo "    (the pause image is already on this node: crictl images | grep pause)."
      echo
      echo "k3s's kubelet watches $(dirname "$MAN") and starts it"
      echo "directly — no scheduler involved. It then publishes a read-only"
      echo "MIRROR pod in the API named 'web-$NODE'."
      echo
      echo "Done when 'web-$NODE' shows Running in the API and is a genuine"
      echo "static pod (config source: file), not a pod you kubectl-created."
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    user: root
    timeout_seconds: 120
    run: |
      MAN=/var/lib/rancher/k3s/agent/pod-manifests/web.yaml
      NODE=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
      MIRROR=web-$NODE

      if [ ! -s "$MAN" ]; then
        echo "not yet: no manifest at $MAN."
        echo "         Write a pod named 'web' there; the kubelet runs it on sight."
        exit 1
      fi

      phase="$(kubectl -n default get pod "$MIRROR" \
        -o jsonpath='{.status.phase}' 2>/dev/null || true)"
      if [ -z "$phase" ]; then
        echo "not yet: the mirror pod '$MIRROR' isn't in the API yet."
        echo "         'crictl ps | grep web' — is the kubelet running the container?"
        echo "         Static-pod mirrors are named <pod>-<nodeName>; on node $NODE"
        echo "         a pod 'web' appears as '$MIRROR'. Give it a few seconds."
        exit 1
      fi

      src="$(kubectl -n default get pod "$MIRROR" \
        -o jsonpath='{.metadata.annotations.kubernetes\.io/config\.source}' 2>/dev/null || true)"
      if [ "$src" != "file" ]; then
        echo "not yet: '$MIRROR' exists but its config source is '$src', not 'file'."
        echo "         That means it isn't a static pod. Remove it and instead place"
        echo "         the manifest in $MAN so the kubelet owns it."
        exit 1
      fi

      if [ "$phase" != "Running" ]; then
        echo "not yet: '$MIRROR' is a static pod (good) but phase=$phase, not Running."
        echo "         'crictl ps -a | grep web' and check the container/image."
        exit 1
      fi

      echo "PASS — '$MIRROR' is a Running static pod sourced from a file. That's"
      echo "the same mechanism that runs a kubeadm control plane's own pods."
      echo
      kubectl -n default get pod "$MIRROR" -o wide 2>/dev/null || true
---
