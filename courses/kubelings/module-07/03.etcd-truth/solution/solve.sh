#!/bin/sh
set -eu
kubectl -n kubelings create configmap etcd-proof --from-literal=marker=i-was-here
