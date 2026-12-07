kubectl -n falco rollout status ds/falco --timeout=120s
# The rule only fires for a shell with a tty, and kubectl allocates one only
# with -it from a terminal; script(1) supplies that terminal here.
script -qec "kubectl exec -it alarm-test -- sh -c id" /dev/null </dev/null
sleep 5
