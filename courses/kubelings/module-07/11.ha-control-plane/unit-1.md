---
kind: unit
title: "HA control plane: three of everything"
name: ha-control-plane-unit
---


> **Root on the node.** Real 3-node HA — etcd quorum, a load balancer, a
> floating endpoint — needs multiple machines. This lab is a single k3s
> server, so read the full topology below (kubeadm and k3s side by side); the
> drill at the bottom then runs the one slice a *single* server can still
> prove for real: **leader election**. You'll kill the scheduler's Lease
> holder on a live node and watch a new identity take over — the exact
> machinery that, on a real HA cluster, moves the leader to a surviving node.
> `su -` (password `kubelings`) gives you root. Builds on `kubeadm-bootstrap`
> (7.10); read that first.

## Why one control-plane node is a countdown

Lesson 7.10's cluster has one control-plane node. When it dies: running
pods keep running (kubelets and containers don't need permission to
continue) — but nothing can *change*. No rescheduling of failed pods, no
scaling, no deploys, no kubectl. Monzo's cascade (M9.1) and every
control-plane war story in M9 turn on this: the control plane is the
cluster's ability to *react*.

HA means surviving the loss of a control-plane node with reaction intact.
The recipe is three-of-everything — but each component multiplies
differently:

| Component | Multiplies how |
|---|---|
| etcd | Raft quorum — **odd counts only**: 3 tolerates 1 loss, 5 tolerate 2 (M7.3/7.6 taught why: majority writes) |
| kube-apiserver | freely — stateless, all active, behind one address |
| scheduler / controller-manager | all running, **one working** — leader election |

## Decision 1 — stacked or external etcd

**Stacked** (default): etcd runs as a static pod on each control-plane
node. 3 nodes = 3 apiservers + 3 etcd members, co-located. One machine
down = one apiserver *and* one etcd member down — fine at 3, but the fates
are coupled, and a second loss kills quorum, not just capacity.

**External**: etcd gets its own 3 machines; control-plane nodes run only
apiserver/scheduler/controller-manager and point at the remote etcd
(`kubeadm init --config` with an `external.etcd` block, certs included).
Decoupled failure domains, double the machines. Managed clouds run this
shape for you; self-managed shops mostly run stacked and accept the
coupling.

k3s offers the same choice with its own names: **embedded etcd** (stacked —
the first server starts with `--cluster-init`, etcd runs inside each `k3s
server` process) or an **external datastore** (`--datastore-endpoint`
pointing at etcd, or at MySQL/PostgreSQL through kine). A single server's
default, SQLite, is neither: it can't be shared, so it can't be HA.

## Decision 2 — the endpoint (irreversible, again)

Every kubelet, every kubeconfig, every join ticket names *one* API address.
On a single-CP cluster that's the node's IP — which is exactly the problem:
certs and configs bake it in. HA needs a **stable virtual endpoint** from
day one:

```sh
kubeadm init \
  --control-plane-endpoint "api.cluster.example:6443" \
  --upload-certs \
  --pod-network-cidr=10.244.0.0/16
```

Rule: **always set `--control-plane-endpoint`, even for a single node** —
it's a DNS name you can repoint; retrofitting one later means re-issuing
certs across the cluster. 7.10 had one irreversible flag; this is the
second.

`--upload-certs` stashes the CA bundle encrypted in a Secret so joining CP
nodes can fetch it (expires after 2h; `kubeadm init phase upload-certs
--upload-certs` re-arms it).

k3s calls it the **fixed registration address**: a DNS name or VIP in front
of the servers, added to the serving certificate with `--tls-san` on every
server, and used as `--server https://<address>:6443` by everything that
joins. The CA travels differently: it lives in the datastore, and the
cluster **token** both authenticates a joining node and decrypts that
bootstrap data.

## Who answers on that endpoint

The endpoint must resolve to *some healthy apiserver*:

- **Cloud**: an L4 load balancer with a `/readyz` health check — done.
- **On-prem classic**: **keepalived** (one VIP floats between CP nodes via
  VRRP) + **HAProxy** (spreads TCP across all three apiservers). Runs as
  static pods or systemd units on the CP nodes themselves.
- Skipping the LB and pointing DNS at one node's IP quietly rebuilds the
  single point of failure with extra steps — the most common fake-HA.

## Joining the other two

```sh
kubeadm join api.cluster.example:6443 --token … \
  --discovery-token-ca-cert-hash sha256:… \
  --control-plane --certificate-key <from --upload-certs>
```

Same join as a worker plus `--control-plane`: the node pulls the CA bundle,
generates its component certs, writes its static-pod manifests, and (if
stacked) its etcd member joins the Raft cluster. Repeat once more; quorum
at three.

The k3s equivalent, on each additional server:

```sh
k3s server --server https://api.cluster.example:6443 --token <cluster token> \
  --tls-san api.cluster.example
```

The new server pulls the CA from the datastore, issues its own certs, and its
embedded etcd joins as a new member.

```sh
kubectl get nodes -l node-role.kubernetes.io/control-plane
kubectl -n kube-system exec etcd-cp1 -- etcdctl member list …   # kubeadm: 3 members
etcdctl member list …                                           # k3s: run on a server node
```

## The singletons: leader election

Three schedulers can't all place pods — they'd fight (7.2 showed one
scheduler binding; imagine three racing). Scheduler and
controller-manager run **active-passive**: each replica tries to hold a
**Lease**:

```sh
kubectl -n kube-system get leases
# kube-scheduler            cp2_0a4f…   (holder = current leader)
# kube-controller-manager   cp1_9be2…
```

The holder renews every few seconds (those renewals are the
`system-leader-election` APF lane from 7.8 — now you know why it outranks
everything). Leader dies → lease expires (~15s) → another replica acquires
it → reconciliation resumes. Watch a failover live: `kubectl get lease
kube-scheduler -n kube-system -w` while stopping the leader's kubelet (on
kubeadm) or its `k3s` service (on k3s).

k3s detail: a single server on SQLite switches leader election off (one
replica, nothing to fight over). With embedded etcd it's on, because a second
server could join at any moment.

## Concept validation on a laptop

kind assembles the whole shape — 3 CP nodes, embedded HAProxy as the
endpoint — in one file:

```yaml
# ha.yaml — kind: 3 control-plane + 2 workers
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
  - role: control-plane
  - role: control-plane
  - role: control-plane
  - role: worker
  - role: worker
```

```sh
kind create cluster --name ha --config ha.yaml
docker ps | grep haproxy          # the "load balancer"
kubectl -n kube-system get pods | grep -E 'etcd|apiserver'   # three of each
kubectl -n kube-system get leases # the singletons' election
```

Kill a control-plane container and watch: kubectl still answers (HAProxy
routes around it), leases change holders, etcd stays writable — 2 of 3 is
still a majority.

## Takeaway

- HA = odd etcd count (quorum) + N stateless apiservers (LB) + leader
  election for the singletons. Three different replication strategies, one
  cluster.
- `--control-plane-endpoint` (kubeadm) / fixed registration address plus
  `--tls-san` (k3s) on day one, always — the second irreversible decision.
- Stacked etcd couples failure domains; external decouples them at double
  the machine cost. Know which one you're running before the incident.
- A VIP/LB nobody health-checks, or DNS pinned to one node, is fake HA —
  test by actually killing a control-plane node in staging.
- CKA asks the topology diagram + the join flags; M9's cascades show what
  the topology is *for*.

## Your turn

This lab is one k3s server, so you can't build real etcd-quorum HA here —
but it already runs the HA-capable pieces. `init` switched it to embedded
etcd (if an earlier lesson hadn't), which also turned on leader election. As
root, look at the etcd side first:

```sh
C=/var/lib/rancher/k3s/server/tls/etcd
etcdctl --endpoints=https://127.0.0.1:2379 --cacert=$C/server-ca.crt \
  --cert=$C/server-client.crt --key=$C/server-client.key member list -w table
```

One member: quorum is 1 of 1, so losing it loses the cluster — the countdown
from the top of this page. A second server joining with `--server` would show
up here as a second member (and, at two, make things *worse*: quorum 2 of 2).

The **leader-election** machinery, though, is fully alive on a single node,
and it's the half people understand least. `init` recorded who currently
holds the `kube-scheduler` Lease. That `holderIdentity` is `<node>_<uuid>` —
a specific *process*.

Kill that process and prove a **new identity** has to acquire the Lease before
scheduling can resume:

1. Look at the Leases: `kubectl -n kube-system get leases`.
2. Kill the current scheduler leader.
3. Watch the Lease's `holderIdentity` change to a new one that's actively
   renewing.

The check passes once the holder differs from the baseline **and** the new
holder is renewing (i.e. it's a live leader, not just a dead one).

<!-- d2:quorum -->
```text
    ┌─────────────┐    
    │one endpoint │    
    │             │    
    └─────────────┘    
           │           
     load balanced     
           │           
           ▼           
   ┌─────────────────┐ 
   │3 control planes │ 
   │                 │ 
   └─────────────────┘ 
           │           
writes need a majority 
           │           
           ▼           
  ┌───────────────────┐
  │etcd quorum 2 of 3 │
  │                   │
  └───────────────────┘
```
<!-- /d2:quorum -->

<details>
<summary>Hint</summary>

On k3s the scheduler isn't a pod at all: the API server, scheduler and
controller-manager all run inside the one `k3s` process, so there is nothing
in `kube-system` to delete. (On kubeadm it's a static pod, and `kubectl
delete pod kube-scheduler-<node>` doesn't work either — that only removes
the API mirror; the container keeps running and keeps the Lease.)

To kill the leader you restart the process that holds it — new process, new
uuid:

```sh
kubectl -n kube-system get lease kube-scheduler \
  -o jsonpath='{.spec.holderIdentity}{"\n"}'           # before

su -c 'systemctl restart k3s'                          # password: kubelings

kubectl -n kube-system get lease kube-scheduler -w     # the new holder
```

Restarting k3s doesn't touch your pods: its unit only kills the k3s process,
and the containers keep running. (Restarting just the controller-manager
isn't an option here, and wouldn't satisfy the check anyway — it pins the
scheduler Lease specifically.)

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


```sh
# 1 · who holds the scheduler Lease right now
kubectl -n kube-system get lease kube-scheduler \
  -o jsonpath='{.spec.holderIdentity}{"\n"}'
# lab_1a2b3c…   <- a specific process

# 2 · kill that leader for real: on k3s the scheduler lives in the k3s process
su -c 'systemctl restart k3s'                     # password: kubelings

# 3 · a new process acquires the Lease and renews it every few seconds
kubectl -n kube-system get lease kube-scheduler -w
# holderIdentity: lab_9f8e7d…   <- new uuid
```

## Root cause, restated

Nothing broke — you rehearsed a failover. On this single node the "new leader"
happens to be a fresh process on the *same* machine, but the mechanism is
identical to real HA: the holder renews a Lease every few seconds; when it
stops (crash, node loss), the Lease goes stale after its duration (~15s) and
any other candidate races to acquire it. On a 3-CP cluster the acquirer is a
scheduler on a *surviving* node, and reconciliation resumes there — which is
the entire point of running three of the singletons active-passive. The etcd
half of HA you couldn't do here (one member can't lose a member and keep
quorum); leader election you just did for real.

</details>
