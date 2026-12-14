## The real incident

**Moonlight** (developer job marketplace, GKE). Their status page one morning:
website down, API down — **100% traffic loss**. The postmortem's punchline: every
replica of the affected service had been scheduled onto **the same node**, and
that node experienced a kernel panic. Redundant replicas, zero redundancy.

Source: [Moonlight outage post-mortem](https://updates.moonlightwork.com/outage-post-mortem-87370)

The uncomfortable truth this incident teaches: **the scheduler does not spread
replicas for you.** People assume it must — surely three replicas means three
nodes? No. The scheduler optimizes *fit* (resources, constraints), and several
forces actively encourage stacking: bin-packing scoring, image locality (the
node that already pulled your image scores higher), and in Moonlight's case a
resource crunch that made one node the only viable target. Spreading is a
*constraint you must declare*, not a default you receive.

## This cluster, right now

`website` runs 3 replicas — all pinned to one node by a `nodeSelector`
somebody added months ago ("it was faster on that node"). Kill that node and
you've re-run Moonlight's morning.

This lab is a **single-node** k3s cluster, so it can't show you replicas
landing on different hosts — there is only one. What it can show you is the
part that matters: the pin, the spreading rule that replaces it, and how the
scheduler behaves when the rule asks for more failure domains than exist.

```sh
kubectl -n kubelings get pods -l app=website -o wide   # NODE column: all identical
```

<figure class="lesson-diagram">
<img src="/diagrams/incident-same-node-placement.svg" alt="incident-same-node placement diagram" loading="lazy">
</figure>

## Your task

Make one node's death survivable — as far as the cluster can:

1. Remove the hard pin.
2. Declare spreading on `kubernetes.io/hostname` — topology spread or
   anti-affinity — so that on any cluster with more than one node the 3
   replicas land on distinct nodes.
3. Fully Available afterward — on this one-node lab too, which rules out a
   *hard* rule that can't be satisfied here.

Try the hard version first, to see the scheduler tell the truth:
`requiredDuringSchedulingIgnoredDuringExecution` anti-affinity on hostname
leaves the new pods `Pending` with *didn't match pod anti-affinity rules*:
at most one replica could ever run here, and the rollout stalls rather than
stack them. Three replicas, one failure domain. Then switch to the soft form
below, which the check expects.
