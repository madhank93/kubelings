#!/bin/sh
set -eu
tok=$(k3s token create --ttl 2h --description "new worker")
echo "k3s agent --server https://$(hostname -I | cut -d' ' -f1):6443 --token $tok" >/root/join-command.txt
