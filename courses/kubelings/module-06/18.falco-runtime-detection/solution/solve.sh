kubectl -n falco rollout status ds/falco --timeout=120s
# -t allocates a terminal: the rule only fires for a shell with a tty
kubectl exec -t alarm-test -- sh -c id
sleep 5
