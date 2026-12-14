---
kind: unit
title: "Topology spread: balance, not just separation"
name: topology-spread-unit
---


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

<!-- d2:skew -->
```text
 ┌───────────────┐                                
 │node A: 5 pods │────excess────┐                 
 │               │              └──▶┌────────────┐
 └───────────────┘                  │ maxSkew 1  │
  ┌──────────────┐              ┌──▶│            │
  │node B: 1 pod │──────cap─────┘   └────────────┘
  │              │                                
  └──────────────┘                                
```
<!-- /d2:skew -->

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

<details>
<summary>Hint</summary>

```sh
kubectl -n kubelings patch deploy sessions --type=strategic -p '
spec:
  template:
    spec:
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: ScheduleAnyway
          labelSelector:
            matchLabels: {app: sessions}
'
kubectl -n kubelings rollout restart deploy/sessions
kubectl -n kubelings rollout status deploy/sessions
```

</details>

::simple-task
---
:tasks: tasks
:name: verify_done
---
#active
Solve the task above — this check turns green once verification passes.

#completed
✅ Solved — nicely done!
::

<details>
<summary>Solution</summary>


## How the imbalance happened (no villain required)

The original stacking came from a pin, but the pattern arises organically:
rolling updates surge onto whichever nodes have room *at that moment*; scale-ups
land on the emptiest node *right then*; node replacements shuffle everything.
Placement is a sequence of locally-greedy decisions. **Without a declared
constraint, balance is an accident that decays.**

## maxSkew math (worth being precise)

Skew = (pods in fullest domain) − (pods in emptiest *eligible* domain).

- 6 replicas, 2 workers, `maxSkew: 1` → 3+3 (or 4+2 briefly during rollouts).
- 6 replicas, 1 node (this lab) → 6, skew 0: satisfied, and still a single
  point of failure. `minDomains` is how you make "not enough domains" visible.
- `whenUnsatisfiable: DoNotSchedule` makes it a hard filter — safe-sounding,
  but during a node outage it can refuse to schedule *anywhere* (the remaining
  node would exceed skew), converting partial degradation into full. That's why
  the fleet default is `ScheduleAnyway` + an alert on observed skew.
- A kubeadm control plane doesn't count: its taint makes it ineligible, and
  eligible domains are what skew is computed over. (A k3s server carries no
  such taint — this lab's one node is both control plane and worker.)

## vs anti-affinity, one line each

- **Anti-affinity:** binary separation. Right when co-location is *forbidden*
  (two replicas of a quorum member on one node = data loss risk).
- **Topology spread:** proportional balance. Right when replicas > domains —
  which is most real services.
- They compose: spread across zones + anti-affinity within zone is a common
  production pair.

## Prevention

- Any service with replicas > node count: spread constraint in the template,
  from day one.
- Watch actual balance, not just the spec:
  `kubectl get pods -l app=X -o wide | awk '{print $7}' | sort | uniq -c` —
  the verify check's exact logic, worth an alias.

</details>
