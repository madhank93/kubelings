#!/bin/sh
set -eu
printf "net.ipv4.ip_forward = 1\nnet.bridge.bridge-nf-call-iptables = 1\n" >/etc/sysctl.d/k8s.conf
/usr/sbin/sysctl --system >/dev/null
