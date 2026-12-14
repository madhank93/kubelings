---
kind: lesson
title: 'Certificates: the outage scheduled a year in advance'
description: |
  Kubernetes control planes mint one-year certificates, and expired certs are
  a whole-cluster lockout that arrives on schedule. Run the real drill on this
  lab's k3s server: certificate check, rotate, restart — and prove the API
  server is actually serving the new certificate, not just holding it on
  disk, and that kubectl still gets in.
name: cert-rotation
slug: cert-rotation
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
      T=/var/lib/rancher/k3s/server/tls
      CRT=$T/serving-kube-apiserver.crt
      BASE=/root/kubelings-cert-baseline

      # The lab terminal runs as learner; this is how it gets root on the node.
      echo 'root:kubelings' | /usr/sbin/chpasswd

      # A rotate without a restart leaves the leaves deleted on disk; a restart
      # regenerates them, so the baseline below is always a real certificate.
      [ -s "$CRT" ] || systemctl restart k3s

      end_of() { openssl x509 -enddate -noout -in "$1" 2>/dev/null | cut -d= -f2; }
      epoch_of() { date -d "$1" +%s 2>/dev/null || echo 0; }
      # What kube-apiserver is SERVING on its own port (k3s proxies 6443 to it):
      # the certificate it loaded at startup, not necessarily the one on disk.
      served_end() { echo | openssl s_client -connect 127.0.0.1:6444 2>/dev/null \
        | openssl x509 -enddate -noout 2>/dev/null | cut -d= -f2 || true; }

      disk_end="$(end_of "$CRT")"
      served="$(served_end)"
      printf 'disk_epoch=%s\nserved_epoch=%s\n' \
        "$(epoch_of "$disk_end")" "$(epoch_of "${served:-}")" >"$BASE"
      chmod 600 "$BASE"

      echo "Control-plane PKI, as of right now:"
      echo
      k3s certificate check --output table 2>/dev/null | grep -v 'CertSign' | head -20 || true
      echo
      echo "apiserver cert on disk      expires: ${disk_end:-unknown}"
      echo "apiserver cert being SERVED expires: ${served:-unknown}"
      echo
      echo "Those two are the same today. Your job is to make both of them later"
      echo "than they are now — which takes two different actions."
      echo
      echo "Root on this node: su -   (password: kubelings)"
      echo "(baseline recorded in $BASE — don't edit it, the check reads it)"
  verify_done:
    needs:
      - init_scenario
    machine: cplane-01
    user: root
    run: |
      CRT=/var/lib/rancher/k3s/server/tls/serving-kube-apiserver.crt
      BASE=/root/kubelings-cert-baseline

      if [ ! -s "$BASE" ]; then
        echo "not yet: baseline file $BASE is missing — re-run init for this lesson."
        exit 1
      fi
      # shellcheck disable=SC1090
      . "$BASE"

      epoch_of() { date -d "$1" +%s 2>/dev/null || echo 0; }
      if [ ! -s "$CRT" ]; then
        echo "not yet: $CRT is gone."
        echo "         'k3s certificate rotate' backs the leaf certificates up and"
        echo "         deletes them; k3s only issues new ones when it starts:"
        echo "           systemctl restart k3s"
        exit 1
      fi
      disk_now="$(epoch_of "$(openssl x509 -enddate -noout -in "$CRT" 2>/dev/null | cut -d= -f2)")"
      served_now="$(epoch_of "$(echo | openssl s_client -connect 127.0.0.1:6444 2>/dev/null \
        | openssl x509 -enddate -noout 2>/dev/null | cut -d= -f2)")"

      if [ "${disk_now:-0}" -le "${disk_epoch:-0}" ]; then
        echo "not yet: the API server certificate on disk still has its original expiry."
        echo "         Nothing has been renewed yet:"
        echo "           k3s certificate check --output table"
        echo "           systemctl stop k3s && k3s certificate rotate && systemctl start k3s"
        exit 1
      fi
      if [ "${served_now:-0}" -le "${served_epoch:-0}" ]; then
        echo "not yet: the certificate ON DISK is renewed, but kube-apiserver is still"
        echo "         SERVING the old one — it loaded that into memory at startup."
        echo "         Renewed files are not renewed certs: systemctl restart k3s"
        exit 1
      fi
      if ! KUBECONFIG=/home/learner/.kube/config kubectl --request-timeout=10s get nodes >/dev/null 2>&1; then
        echo "not yet: certs are renewed and served, but the learner's kubeconfig can't"
        echo "         get in. ~/.kube/config should point at /etc/rancher/k3s/k3s.yaml,"
        echo "         which k3s rewrites with a fresh admin certificate when it starts:"
        echo "           ls -l ~/.kube/config"
        exit 1
      fi

      echo "PASS — renewed on disk, served from memory, and kubectl still works."
      echo
      k3s certificate check --output table 2>/dev/null | grep -v 'CertSign' | head -12 || true
---
