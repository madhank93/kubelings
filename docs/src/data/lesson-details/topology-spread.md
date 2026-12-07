## The situation

The session store scaled to 6 replicas last month. Check where they actually
live:

```sh
kubectl -n kubelings get pods -l app=sessions -o wide
```

On a multi-node cluster this pattern shows up as something like
5-on-one-node, 1-elsewhere. Not one node (you fixed that pattern in the
Moonlight lesson) — but nowhere near balanced. Lose the heavy node and
you lose ~83% of session capacity in one blink; the survivors take 6× their
normal load and probably OOM in the aftershock. Partial stacking is the subtler
cousin of full stacking, and anti-affinity **cannot express the fix**: it only
knows "together / not together". With 6 replicas and 2 workers, *some*
co-location is mandatory — the question is *how much*, and that's a counting
question.

This lab is a **single-node** k3s cluster, so every replica sits on the one
node — there's nothing to balance *across*, and the drill below is about
declaring the policy and reading how the scheduler counts. Keep that in mind
for the numbers: the skew math is the same, it just has one domain to work
with here.

`topologySpreadConstraints` is the counting tool:

```yaml
topologySpreadConstraints:
  - maxSkew: 1                          # |domainMax - domainMin| ≤ 1
    topologyKey: kubernetes.io/hostname # what counts as a domain
    whenUnsatisfiable: ScheduleAnyway   # soft (score) vs DoNotSchedule (filter)
    labelSelector:
      matchLabels: {app: sessions}
```

<figure class="lesson-diagram">
<img src="/diagrams/topology-spread-skew.svg" alt="topology-spread skew diagram" loading="lazy">
</figure>

## Your task

1. Declare a spread constraint on `sessions` (hostname domain, maxSkew 1).
2. Re-roll so existing pods re-place under the new rule (`…IgnoredDuring
   Execution` semantics: constraints bind at scheduling time only).
3. End state: 6/6 Available, constraint present in the spec (the check
   requires the *policy*, not lucky placement), per-node counts within
   skew ≤ 2 on any cluster with more than one node.

Then see the counting for yourself. With one eligible domain, skew is always
0 — all six on `lab` satisfies `maxSkew: 1`. Ask for a second domain with
`minDomains` and the scheduler refuses to pretend:

```sh
kubectl -n kubelings create deployment strict --image=nginx:1.27-alpine --replicas=3
kubectl -n kubelings patch deploy strict --type=strategic -p '
spec:
  template:
    spec:
      topologySpreadConstraints:
        - maxSkew: 1
          minDomains: 2
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: DoNotSchedule
          labelSelector:
            matchLabels: {app: strict}
'
kubectl -n kubelings get pods -l app=strict      # 1 Running, the rest Pending
kubectl -n kubelings describe pod -l app=strict | grep -m1 topology
kubectl -n kubelings delete deploy strict
```

With fewer domains than `minDomains`, the missing ones count as holding 0
pods, so one pod per existing domain is the most `maxSkew: 1` allows — the
constraint telling you the cluster has one failure domain, not three.

```sh
kubectl -n kubelings get pods -l app=sessions -o wide | awk '{print $7}' | sort | uniq -c
```
