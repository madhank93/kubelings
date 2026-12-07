---
kind: lesson
title: 'kubeadm: a cluster from three commands'
description: |
  The full kubeadm init → join runbook: what each phase does, the
  pod-network-cidr decision you can't take back, join tokens and their
  expiry, and the CNI step everyone forgets. Then do the join half for
  real on this lab's k3s cluster — every old join token has been revoked,
  and you mint a fresh, expiring one and write the exact join command a new
  worker would run.
name: kubeadm-bootstrap
slug: kubeadm-bootstrap
createdAt: "2026-07-13"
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
      OUT=/root/join-command.txt

      # The lab terminal runs as learner; this is how it gets root on the node.
      echo 'root:kubelings' | /usr/sbin/chpasswd

      # Revoke every bootstrap token, so any token that authenticates at check
      # time was minted after this setup.
      kubectl -n kube-system delete secret \
        --field-selector type=bootstrap.kubernetes.io/token --ignore-not-found >/dev/null
      rm -f "$OUT"

      echo "Every join token on this cluster has been revoked. A new worker is"
      echo "waiting to join. As root (su -, password: kubelings):"
      echo
      echo "  1. Mint a fresh bootstrap token that expires (k3s token create --ttl ...)."
      echo "  2. Write the full join command the worker would run into $OUT:"
      echo "       k3s agent --server https://<this-node>:6443 --token <token>"
      echo
      echo "The token must carry the CA hash (the K10<hash>::<id>.<secret> form)."
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    user: root
    timeout_seconds: 60
    run: |
      OUT=/root/join-command.txt
      if [ ! -s "$OUT" ]; then
        echo "not yet: no join command in $OUT."
        echo "         k3s token create --ttl 2h  → then write 'k3s agent --server … --token …' there."
        exit 1
      fi

      if ! grep -Eq 'https://[^ ]+:6443' "$OUT"; then
        echo "not yet: the join command has no server URL (https://<node>:6443)."
        exit 1
      fi

      tok="$(grep -Eo 'K10[0-9a-f]{64}::[a-z0-9]{6}\.[a-z0-9]{16}' "$OUT" | head -1)"
      if [ -z "$tok" ]; then
        echo "not yet: no bootstrap token in the K10<ca-hash>::<id>.<secret> form in $OUT."
        echo "         'k3s token create' prints exactly that; the bare <id>.<secret>"
        echo "         lacks the CA hash a joining node uses to trust this cluster."
        exit 1
      fi

      hash="${tok#K10}"; hash="${hash%%::*}"
      ca="$(curl -sk https://127.0.0.1:6443/cacerts | sha256sum | cut -d' ' -f1)"
      if [ "$hash" != "$ca" ]; then
        echo "not yet: the CA hash in that token doesn't match this cluster's CA."
        echo "         A worker would refuse to join — mint the token here."
        exit 1
      fi

      cred="${tok#*::}"; id="${cred%%.*}"
      who="$(kubectl --kubeconfig=/dev/null --server=https://127.0.0.1:6443 \
        --certificate-authority=/var/lib/rancher/k3s/server/tls/server-ca.crt \
        --token="$cred" auth whoami -o jsonpath='{.status.userInfo.username}' 2>/dev/null)"
      if [ "$who" != "system:bootstrap:$id" ]; then
        echo "not yet: token $id doesn't authenticate — it was revoked, expired, or"
        echo "         never created. Mint a fresh one: k3s token create --ttl 2h"
        exit 1
      fi

      exp="$(kubectl -n kube-system get secret "bootstrap-token-$id" \
        -o jsonpath='{.data.expiration}' 2>/dev/null)"
      if [ -z "$exp" ]; then
        echo "not yet: token $id never expires. Join tokens should: recreate it"
        echo "         with a --ttl (the default is 24h; '--ttl 0' means forever)."
        exit 1
      fi

      echo "PASS — a fresh, expiring bootstrap token that authenticates, pinned to"
      echo "this cluster's CA, in a join command a new worker can run."
      echo
      k3s token list 2>/dev/null || true
---
