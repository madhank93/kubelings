---
kind: unit
title: "kubeadm: a cluster from three commands"
name: kubeadm-bootstrap-unit
---


> **Root on the node.** Bootstrapping runs as root on real machines —
> host-level, outside the kubectl sandbox. Read the full kubeadm
> `init → join` runbook below; then, since this lab is *already* a live
> single-node k3s cluster (you can't re-`init` one), the drill at the bottom
> exercises the **join half for real**: you mint the credentials a new worker
> needs and write its join command. The lab terminal runs as `learner`; `su -`
> (password `kubelings`) gives you root. Upgrades are deliberately *not* here
> — that's M8.7 (`upgrade-runbook`), same tool, different day.

## What kubeadm is (and isn't)

Everything M7 taught — apiserver, etcd, scheduler, controller-manager,
kubelet (7.4) — has to get onto machines somehow. **kubeadm** is the
official minimal way: it bootstraps a control plane and joins nodes,
generating the certificates, kubeconfigs, and static-pod manifests you've
been reading all module. It does **not** install an OS, a container
runtime, a CNI, or manage machines afterward (that's the platform layer —
Cluster API, M10.5, drives kubeadm for you at fleet scale).

Prerequisites on every node, control plane or worker: a container runtime
(containerd), `kubelet` + `kubeadm` + `kubectl` packages, swap off, and the
`br_netfilter`/ip-forwarding sysctls the install docs list.

## 1 · `kubeadm init` — the control plane

```sh
kubeadm init --pod-network-cidr=10.244.0.0/16
```

That flag deserves its own sentence: it's the address space every pod IP
comes from (M4.10's per-node slices are carved from it). It must not
collide with your VPC/host networks, **your CNI must agree with it**
(Flannel's manifest defaults to exactly `10.244.0.0/16`), and changing it
later is effectively a cluster rebuild. The one irreversible decision in
the ceremony.

Watch the phase output scroll — it's this module in order:

```
[certs]           CA + component certs into /etc/kubernetes/pki
[kubeconfig]      admin.conf, kubelet.conf, … (cert-wrapped identities)
[etcd]            static-pod manifest for local etcd        ← 7.3's database
[control-plane]   apiserver/scheduler/controller-manager    ← static pods (7.4)
                  manifests into /etc/kubernetes/manifests/
[bootstrap-token] join tokens + the cluster-info ConfigMap
[addons]          CoreDNS (pending until CNI!) + kube-proxy DaemonSet
```

The kubelet was already running as a systemd service; it sees the manifest
files appear and starts the control plane — nobody `kubectl apply`s the
apiserver; there's no API to apply it to yet. Chicken, meet static-pod egg.

## 2 · The kubeconfig copy (the step everyone fumbles once)

```sh
mkdir -p $HOME/.kube
sudo cp /etc/kubernetes/admin.conf $HOME/.kube/config
sudo chown $(id -u):$(id -g) $HOME/.kube/config
kubectl get nodes
# control-plane   NotReady   control-plane   1m   v1.31.x
```

`admin.conf` is cluster-admin (M4.11 taught you to treat such files as
standing credentials). And yes — **NotReady is correct**:

## 3 · The CNI step (why NotReady is by design)

M4.10 explained this exactly: no conflist in `/etc/cni/net.d/` → kubelet
reports `NetworkPluginNotReady` → node NotReady, CoreDNS Pending. Install a
CNI whose pod CIDR matches step 1:

```sh
kubectl apply -f https://github.com/flannel-io/flannel/releases/latest/download/kube-flannel.yml
kubectl get nodes -w     # NotReady → Ready as the DaemonSet lands
```

(Pin the manifest version in anything real — the course's own install
policy.)

## 4 · `kubeadm join` — workers

`init`'s last lines printed the ticket:

```sh
kubeadm join 10.0.0.10:6443 --token abcdef.0123456789abcdef \
  --discovery-token-ca-cert-hash sha256:1234…
```

Two credentials doing two jobs: the **token** proves the node may join
(bootstrap-token auth, expires in 24h); the **ca-cert-hash** proves the node
is joining the *right* cluster — it pins the CA so a MITM can't hand your
kubelet a fake control plane. Lost the ticket? Mint a fresh one:

```sh
kubeadm token create --print-join-command
```

On the worker, join runs the short version of init's phases: discovery →
TLS bootstrap (the kubelet requests a client cert via CSR — the
`Node,RBAC` scoping from M6.8 §3 starts here) → kubelet.conf written →
kubelet starts, CNI DaemonSet schedules onto it, node goes Ready.

```sh
kubectl get nodes
# control-plane   Ready    control-plane   12m
# worker-1        Ready    <none>          1m
```

## Reading a bootstrap that went sideways

| Symptom | Almost always |
|---|---|
| `init` hangs at `[wait-control-plane]` | runtime dead or kubelet can't start static pods — `journalctl -u kubelet`, `crictl ps -a` |
| node stays NotReady after join | no/broken CNI (M4.10 triage table) |
| CoreDNS Pending forever | same — CNI |
| `join` fails with x509/token errors | token expired (24h!) or wrong ca-cert-hash — mint a new join command |
| pods can't cross nodes | pod-network-cidr ↔ CNI manifest mismatch — the step-1 decision biting |

`kubeadm reset` on a node undoes its half (then clean `/etc/cni/net.d/` and
iptables yourself — reset tells you what it left behind).

## Takeaway

- The ceremony is: `init` → copy kubeconfig → CNI → `join` ×N. Four moves,
  in that order, CNI is not optional.
- `--pod-network-cidr` is the irreversible flag: match it to the CNI, keep
  it off your real networks.
- Join security = token (may I?) + ca-cert-hash (is this really you?);
  tokens expire by design — `kubeadm token create --print-join-command` is
  the reflex.
- Everything kubeadm writes, this module already taught you to read:
  `/etc/kubernetes/pki`, static-pod manifests, kubeconfigs. The magic is
  file placement.
- CKA's Installation & Configuration domain (~25%) is this page plus the
  upgrade runbook (M8.7) and HA (next lesson).

## The same join on k3s

This lab runs **k3s**, which folds kubeadm's ceremony into its own binary —
`k3s server` is the `init`, `k3s agent` is the `join`, and the CNI (Flannel)
ships built in. The join credentials are the same two ideas:

```sh
k3s token create --ttl 2h          # a bootstrap token, the same kind kubeadm makes
# K10<sha256 of the cluster CA>::<id>.<secret>
k3s agent --server https://<server>:6443 --token K10…::<id>.<secret>
```

The `<id>.<secret>` part is an ordinary Kubernetes bootstrap token — a
`bootstrap-token-<id>` Secret in `kube-system`, with an expiry, listed by
`k3s token list`. The `K10<hash>::` prefix is k3s's ca-cert-hash, folded into
the token: the joining agent fetches the server's CA, hashes it, and refuses
to continue if it doesn't match. Token = *may I?*, hash = *is this really
you?* — exactly kubeadm's split.

## Your turn

You can't `init` a cluster that's already running, and this lab has no second
machine to join — so this drill is the part of the join you do on the control
plane, the part people get wrong: **minting the ticket**. `init` revoked every
bootstrap token on the cluster (the one printed at install time leaked into a
chat log). A new worker is waiting.

Hand it a working join command:

1. Get root (`su -`) and mint a fresh bootstrap token **that expires** —
   `k3s token create --ttl <duration>`.
2. Write the full join command the worker would run into
   `/root/join-command.txt`: `k3s agent --server https://<this node's IP>:6443
   --token <the token you minted>`.

The check reads that file and proves the token would really work: it carries
this cluster's CA hash, it authenticates to the API server as a bootstrap
token, and it has an expiry.

<!-- d2:join -->
```text
    ┌─────────────┐     
    │kubeadm init │     
    │             │     
    └─────────────┘     
           │            
   control plane up     
           │            
           ▼            
 ┌─────────────────────┐
 │join token + CA hash │
 │                     │
 └─────────────────────┘
           │            
     worker enrols      
           │            
           ▼            
    ┌─────────────┐     
    │kubeadm join │     
    │             │     
    └─────────────┘     
```
<!-- /d2:join -->

<details>
<summary>Hint</summary>

Tokens expire by design and the old ones are revoked, so don't hunt for the
one printed when this cluster was built — mint a new one. `k3s token create`
prints the whole token, CA hash included:

```sh
k3s token create --ttl 2h --description "new worker"
# -> K10<hash>::<id>.<secret>
k3s token list                     # it's there, with its expiry
hostname -I                        # an address the worker can reach
```

```sh
echo "k3s agent --server https://<ip>:6443 --token K10<hash>::<id>.<secret>" \
  >/root/join-command.txt
```

`--ttl 0` makes a token that never expires — the opposite of what you want for
a join ticket. kubeadm's equivalent is `kubeadm token create
--print-join-command`, which prints the whole `kubeadm join` line for you.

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
su -                                          # password: kubelings

# mint an expiring bootstrap token; k3s prefixes it with the CA hash
tok=$(k3s token create --ttl 2h --description "new worker")
k3s token list

# the line the new worker runs, as root
echo "k3s agent --server https://$(hostname -I | cut -d' ' -f1):6443 --token $tok" \
  >/root/join-command.txt
cat /root/join-command.txt
```

On a kubeadm cluster the same step is one command on the control plane:

```sh
kubeadm token create --print-join-command
# kubeadm join 10.0.0.10:6443 --token abcdef.0123456789abcdef \
#   --discovery-token-ca-cert-hash sha256:1234…
```

and on the worker, `kubeadm join …` with exactly that line. (A reset node's
stale Node object has to go first — `kubectl delete node <name>` — or the join
aborts with *"a Node named … already exists"*.)

## Root cause, restated

There was no failure to diagnose here — the point is muscle memory for the
one bootstrap operation you genuinely repeat: adding a node. The **token**
answers "may this machine join?" and expires so a leaked one stops working;
the **CA hash** answers "is this the right cluster?" so a MITM can't hand the
new kubelet a fake control plane. Once a node presents both, its kubelet
requests its own client cert via CSR (the TLS bootstrap, `Node,RBAC` scoped),
writes its kubeconfig, and starts — and the CNI DaemonSet finds the new node
by itself, the same reason "NotReady until a CNI exists" from M4.10 runs in
reverse.

</details>
