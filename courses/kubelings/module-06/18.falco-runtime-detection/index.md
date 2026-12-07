---
kind: lesson
title: 'Falco: alarms for the attack you didn''t prevent'
description: |
  Runtime detection with Falco: how the eBPF probe sees every syscall, the
  rules language, writing the shell-in-a-container rule, and the install
  runbook. Then run it for real — install the DaemonSet on a live node,
  spawn an interactive shell in a container, and prove your rule actually
  fired an alert (and that the tty-less exec everyone tries first does not).
name: falco-runtime-detection
slug: falco-runtime-detection
createdAt: "2026-07-13"
playground:
  name: k8s-omni
tasks:
  init_scenario:
    init: true
    machine: cplane-01
    user: root
    timeout_seconds: 420
    run: |
      set -euo pipefail
      export HOME=/root
      # helm reads kubeconfig itself; k3s keeps it outside root's home.
      [ -n "${KUBECONFIG:-}" ] || [ -s "$HOME/.kube/config" ] || export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
      BASE=/var/lib/kubelings/falco-baseline
      # Undo node state other lessons plant (cordons, taints, labels). A tainted
      # node keeps pods Pending, and NoExecute also stalls the namespace delete.
      for n in $(kubectl get nodes -o name); do
        kubectl uncordon "${n#node/}" >/dev/null
        kubectl taint node "${n#node/}" dedicated- >/dev/null 2>&1 || true
        kubectl taint node "${n#node/}" kubelings/maintenance- >/dev/null 2>&1 || true
        kubectl label node "${n#node/}" kubelings/rack- kubelings.dev/maintenance-done- >/dev/null
      done

      # helm is not preinstalled on this node — pin and verify it ourselves.
      HELM_VERSION=v3.16.4
      if ! command -v helm >/dev/null 2>&1; then
        echo "Fetching Helm ${HELM_VERSION}..."
        curl -fsSL "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz" -o /tmp/helm.tgz
        curl -fsSL "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz.sha256sum" \
          | awk '{print $1"  /tmp/helm.tgz"}' | sha256sum -c - >/dev/null
        tar xzf /tmp/helm.tgz -C /tmp
        install /tmp/linux-amd64/helm /usr/local/bin/helm
      fi

      # A values file, not --set-file: this is how you'd pin real config anyway.
      # Requests are trimmed to fit a 2-CPU / 4 GiB node; the chart's default
      # CRI socket list already includes k3s's /run/k3s/containerd/containerd.sock.
      cat >/tmp/falco-values.yaml <<'VALUES'
      driver:
        kind: modern_ebpf
      tty: true
      resources:
        requests: {cpu: 50m, memory: 128Mi}
        limits: {memory: 512Mi}
      falcoctl:
        artifact:
          follow:
            enabled: false
      VALUES

      echo "Installing Falco (modern eBPF) as a DaemonSet — one privileged"
      echo "sensor per node; this pulls the images and rules, ~1-2 min..."
      helm upgrade --install falco falco \
        --repo https://falcosecurity.github.io/charts --version 9.2.2 \
        --namespace falco --create-namespace \
        -f /tmp/falco-values.yaml >/dev/null
      kubectl -n falco rollout status ds/falco --timeout=300s

      # A fresh container for the learner to exec into.
      kubectl delete pod alarm-test --ignore-not-found --wait=true >/dev/null
      kubectl run alarm-test --image=busybox:1.36 --restart=Never -- sleep 3600 >/dev/null
      kubectl wait --for=condition=Ready pod/alarm-test --timeout=60s >/dev/null

      # Baseline: shell-in-container alerts naming alarm-test right now. The
      # check passes only once this count goes up.
      base_count="$(kubectl -n falco logs -l app.kubernetes.io/name=falco \
        --tail=-1 2>/dev/null | grep 'k8s_pod_name=alarm-test' \
        | grep -ciE 'shell (was spawned|in a container)' || true)"
      mkdir -p "$(dirname "$BASE")"
      printf 'ALERT_BASELINE=%s\n' "${base_count:-0}" >"$BASE"
      chmod 600 "$BASE"

      echo
      echo "Falco is up (its default ruleset already carries the shell-in-a-"
      echo "container rule you dissected), and pod default/alarm-test is waiting."
      echo "Matching alerts so far: ${base_count:-0}."
      echo
      echo "Make the rule fire by getting a real interactive shell inside the"
      echo "container."
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    user: root
    run: |
      BASE=/var/lib/kubelings/falco-baseline
      [ -n "${KUBECONFIG:-}" ] || [ -s "${HOME:-/root}/.kube/config" ] || export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

      if [ ! -s "$BASE" ]; then
        echo "not yet: baseline file $BASE is missing — re-run init for this lesson."
        exit 1
      fi
      # shellcheck disable=SC1090
      . "$BASE"

      if ! kubectl -n falco rollout status ds/falco --timeout=10s >/dev/null 2>&1; then
        echo "not yet: the Falco DaemonSet isn't Ready — the sensor has to be up"
        echo "         before it can see anything. kubectl -n falco get pods"
        exit 1
      fi

      now_count="$(kubectl -n falco logs -l app.kubernetes.io/name=falco \
        --tail=-1 2>/dev/null | grep 'k8s_pod_name=alarm-test' \
        | grep -ciE 'shell (was spawned|in a container)' || true)"

      if [ "${now_count:-0}" -le "${ALERT_BASELINE:-0}" ]; then
        echo "not yet: no shell-in-container alert for alarm-test has fired since init."
        echo
        echo "         The most common miss: a tty-less exec. The rule needs a"
        echo "         controlling terminal (proc.tty != 0), so:"
        echo "           kubectl exec alarm-test -- sh -c 'id'      # NO tty -> quiet"
        echo "           kubectl exec -it alarm-test -- sh          # real shell -> fires"
        echo "         Run the second one, type a command, exit, then check again."
        exit 1
      fi

      echo "PASS — the rule fired. Falco saw the interactive shell and logged it:"
      echo
      kubectl -n falco logs -l app.kubernetes.io/name=falco --tail=-1 2>/dev/null \
        | grep 'k8s_pod_name=alarm-test' | grep -iE 'shell (was spawned|in a container)' | tail -2
---
