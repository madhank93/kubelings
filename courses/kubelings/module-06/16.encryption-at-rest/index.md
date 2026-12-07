---
kind: lesson
title: 'Encryption at rest: the full runbook'
description: |
  Encrypt Secrets at rest on a real control plane: turn on k3s's secrets
  encryption (an EncryptionConfiguration it manages for you), restart the
  server, and prove ciphertext with etcdctl — then run the re-encrypt
  migration everyone forgets. Covers provider order semantics, aescbc vs KMS v2, and key
  rotation without locking yourself out.
name: encryption-at-rest
slug: encryption-at-rest
createdAt: "2026-07-13"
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
      # k3s starts on SQLite (through kine); cluster-init migrates the data into
      # embedded etcd on the next start. One-way, and kept for later lessons.
      if [ ! -d /var/lib/rancher/k3s/server/db/etcd ]; then
        mkdir -p /etc/rancher/k3s/config.yaml.d
        echo 'cluster-init: true' >/etc/rancher/k3s/config.yaml.d/10-embedded-etcd.yaml
        systemctl restart k3s
      fi
      # etcdctl isn't shipped with k3s: install a pinned, checksummed release once.
      if ! command -v etcdctl >/dev/null; then
        V=v3.7.4 T=$(mktemp -d)
        curl -fsSL -o "$T/e.tgz" "https://github.com/etcd-io/etcd/releases/download/$V/etcd-$V-linux-amd64.tar.gz"
        echo "a0d47d07d081c12611fe69dc81a16ae8dd758401c0fe3a83d508823a1dac558e  $T/e.tgz" | sha256sum -c - >/dev/null
        tar -xzf "$T/e.tgz" -C "$T" --strip-components=1 "etcd-$V-linux-amd64/etcdctl" "etcd-$V-linux-amd64/etcdutl"
        install -m 755 "$T/etcdctl" "$T/etcdutl" /usr/local/bin/
        rm -rf "$T"
      fi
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
      kubectl -n "$NS" delete secret db-creds --ignore-not-found >/dev/null 2>&1 || true
      kubectl -n "$NS" create secret generic db-creds \
        --from-literal=username=app \
        --from-literal=password=s3cure-NEW-9917 >/dev/null
      echo "Created Secret kubelings/db-creds."
      echo
      echo "Now look at what is actually on disk:"
      C=/var/lib/rancher/k3s/server/tls/etcd
      etcdctl --endpoints=https://127.0.0.1:2379 --cacert=$C/server-ca.crt \
        --cert=$C/server-client.crt --key=$C/server-client.key \
        get /registry/secrets/"$NS"/db-creds 2>/dev/null \
        | head -c 400 | tr -c '[:print:]\n' '.' || true
      echo
      if k3s secrets-encrypt status 2>/dev/null | grep -q 'Encryption Status: Enabled'; then
        echo "↑ this lab already encrypts Secrets (an earlier run turned it on), so"
        echo "  db-creds went to disk as ciphertext from the start."
      else
        echo "↑ 's3cure-NEW-9917' is sitting there in plaintext, in every etcd"
        echo "  snapshot ever taken. RBAC guards the API; it does not guard the disk."
      fi
      echo
      echo "Root on this node: su -   (password: kubelings)"
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    user: root
    run: |
      NS=kubelings
      PLAIN=s3cure-NEW-9917

      # The Secret must still decrypt through the API: encryption is meant to be
      # transparent to clients, so deleting or rewriting the data is not a fix.
      got="$(kubectl -n "$NS" get secret db-creds -o jsonpath='{.data.password}' 2>/dev/null \
        | base64 -d 2>/dev/null || true)"
      if [ "$got" != "$PLAIN" ]; then
        echo "not yet: kubelings/db-creds no longer reads back as its original value."
        echo "         Encryption must be transparent to API clients — don't delete or"
        echo "         change the Secret, encrypt it where it is stored."
        exit 1
      fi

      raw="$(mktemp)"
      C=/var/lib/rancher/k3s/server/tls/etcd
      etcdctl --endpoints=https://127.0.0.1:2379 --cacert=$C/server-ca.crt \
        --cert=$C/server-client.crt --key=$C/server-client.key \
        get /registry/secrets/"$NS"/db-creds >"$raw" 2>/dev/null || true
      if [ ! -s "$raw" ]; then
        echo "not yet: could not read the etcd row for kubelings/db-creds."
        exit 1
      fi

      if grep -qa "$PLAIN" "$raw"; then
        echo "not yet: the raw etcd row still contains the plaintext password."
        echo "         Enabling encryption only affects NEW writes. Rewrite what is"
        echo "         already there:  kubectl -n $NS get secrets -o json | kubectl replace -f -"
        echo "         (or k3s's own:  k3s secrets-encrypt reencrypt)"
        exit 1
      fi
      if ! grep -qa 'k8s:enc:' "$raw"; then
        echo "not yet: the etcd row carries no 'k8s:enc:' prefix, so the apiserver is"
        echo "         not encrypting Secrets. Check that secrets-encryption is on in"
        echo "         the k3s config and that k3s actually restarted:"
        echo "           k3s secrets-encrypt status"
        exit 1
      fi
      echo "PASS — db-creds still decrypts through the API, and on disk it is ciphertext."
      echo "       etcd backups of this cluster no longer leak your Secrets."
---
