#!/bin/sh
set -eu
# Plain HTTP on purpose: TLS can't validate while the clock is wrong.
now=$(curl -sI -m 10 http://deb.debian.org/ | sed -n 's/^[Dd]ate: //p' | tr -d '\r')
date -s "$now"
for _ in $(seq 60); do
  [ "$(kubectl --request-timeout=5s get nodes -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)" = True ] && exit 0
  sleep 2
done
exit 1
