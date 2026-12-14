> **Root on the node.** The commands here run *on a control-plane host* as
> root against etcd's data and certs — outside this course's kubectl-only
> sandbox by design. This lab is a single k3s server with embedded etcd, and
> you will actually destroy and restore it: read the runbook (k3s and kubeadm
> side by side), then do the drill at the bottom. `su -` (password
> `kubelings`) gives you root. CKA expects the kubeadm commands cold.

## Why this is the runbook that matters

Lesson 7.3 established it: **etcd is the cluster** — every object you've ever
applied is a key under `/registry/...`. Lose etcd without a backup and the
cluster isn't degraded, it's *gone*: every Deployment, Secret, CRD, and
namespace, unrecoverable. And when Reddit's Pi-Day upgrade (9.3) went
sideways, the path back was exactly this runbook — executed under pressure,
never rehearsed, five hours.

## Taking a snapshot

**k3s** wraps the snapshot in its own command — it knows where its embedded
etcd and certs are:

```sh
k3s etcd-snapshot save --name pre-change --dir /backup
k3s etcd-snapshot ls --dir /backup       # name, location, size, created
```

The file lands as `/backup/pre-change-<node>-<unix time>`. k3s also takes
scheduled snapshots on its own (every 12 hours by default, five kept, in
`/var/lib/rancher/k3s/server/db/snapshots/`).

**kubeadm** has no wrapper: etcd speaks TLS to everyone, including its admin
tool, so every command carries three cert flags — memorize the shape, not the
paths:

```sh
ETCDCTL_API=3 etcdctl snapshot save /backup/etcd-$(date +%F).db \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key
```

(On k3s the same shape works against `/var/lib/rancher/k3s/server/tls/etcd/`
— `server-ca.crt`, `server-client.crt`, `server-client.key`.)

Verify it immediately — an unverified backup is a hope, not a backup:

```sh
etcdutl snapshot status /backup/pre-change-lab-1796635840 --write-out=table
# hash | revision | total keys | total size — nonzero keys or it's garbage
```

What's *in* it: a point-in-time copy of the whole keyspace. What's *not*:
anything on nodes (images, volumes — that's Module 3's storage story), and
nothing is encrypted unless you configured encryption at rest (6.16) — **an
etcd snapshot contains every Secret in the cluster; store it like one.**

## Restoring — the part with the sharp edges

The mental model that prevents most mistakes: **restore does not "load data
into" your etcd. It builds a brand-new data directory from the snapshot, and
etcd starts on that instead.**

**k3s** does the whole dance in one flag, with the server stopped:

```sh
systemctl stop k3s
k3s server --cluster-reset \
  --cluster-reset-restore-path=/backup/pre-change-lab-1796635840 \
  --node-ip=<the server's node IP>     # same flags the service runs with
systemctl start k3s
```

`--cluster-reset` moves the live data dir aside
(`/var/lib/rancher/k3s/server/db/etcd-old-<time>`), restores the snapshot
into a fresh one as a single-member cluster, prints *"restart without
--cluster-reset flag now"*, and exits. Starting the service brings the
control plane back on the snapshot's world.

The flag that bites on k3s: the reset runs **outside** the systemd unit, so
it doesn't get the unit's command-line flags. If the server normally runs
with `--node-ip` (this lab's does — `systemctl cat k3s`), pass the same value
to the reset, or the restored member advertises a different peer address and
the next start waits forever: *"this server is not a member of the etcd
cluster"*. Flags kept in `/etc/rancher/k3s/config.yaml` don't have this
problem — the reset reads the config file too.

**kubeadm** makes the steps explicit:

```sh
# 1. Restore into a NEW dir (never the live one). etcd 3.6+ moved restore
#    into etcdutl; carry the node's identity and a fresh cluster token.
etcdutl snapshot restore /backup/etcd-2026-07-07.db \
  --name cplane-01 \
  --initial-cluster cplane-01=https://<node-ip>:2380 \
  --initial-advertise-peer-urls https://<node-ip>:2380 \
  --initial-cluster-token restored-$(date +%s) \
  --data-dir=/var/lib/etcd-restored

# 2. Stop the API server & etcd: move the static-pod manifests out
mv /etc/kubernetes/manifests/kube-apiserver.yaml /root/
mv /etc/kubernetes/manifests/etcd.yaml /root/

# 3. Point etcd at the restored dir (etcd.yaml's hostPath volume:
#    /var/lib/etcd → /var/lib/etcd-restored), then put the manifests back
mv /root/etcd.yaml /root/kube-apiserver.yaml /etc/kubernetes/manifests/
```

The sharp edges, in the order they cut people:

- **Time travel is total.** Everything after the snapshot is gone — but the
  *data plane* is still running the newer reality. Controllers reconcile the
  restored spec against live state (7.1): pods created since the snapshot get
  orphaned or killed, pods deleted since come back. A restore is not "undo
  one mistake"; it's "move the whole cluster's brain back in time."
- **Multi-node etcd**: a restored member believes it's founding a new
  cluster (new cluster ID), and mixing restored with non-restored members
  fails with cluster-ID mismatch. kubeadm: restore on *every* member with
  matching `--initial-cluster` flags. k3s: reset and restore on one server,
  then wipe the other servers' `db/` and let them rejoin it. Quorum math from
  7.3 applies to the new cluster from second one.
- **The certs weren't in the snapshot.** kubeadm's PKI lives in
  `/etc/kubernetes/pki/`, on disk. (k3s stores its CA in the datastore,
  encrypted with the cluster **token** — so a k3s snapshot restores only
  with the token it was taken under. Back the token up with the snapshot.)
  Reddit's long tail was partly this category — the cluster's *identity*
  (certs, node bootstrap, addon config) is outside the data you backed up,
  and your DR plan must cover both or restore day becomes discovery day.

## The actual prevention program

- **Scheduled snapshots** — k3s's built-in schedule (`etcd-snapshot-schedule-cron`,
  with S3 upload), or a CronJob-shaped job (2.5) on kubeadm control-plane
  nodes — shipped **off-cluster** (a backup stored in the cluster it backs up
  shares its fate — the Datadog lesson, M8, again), with `snapshot status`
  verification and retention.
- **Rehearse the restore quarterly** on a throwaway cluster: snapshot from
  prod, restore, `kubectl get all -A`, count objects. The runbook above
  should be a script with your paths and flags in it before the day it's
  needed. Untested restores are recovery *hypotheses* (9.3).
- **Alert on backup age**, not just backup jobs succeeding — a CronJob that's
  been Suspended for a month passes every run it doesn't make.
- Managed clusters (EKS/GKE/AKS): the provider snapshots etcd — but *your*
  restore story is "recreate from git" (3.6's GitOps argument). Velero and
  friends cover the object-level backup niche in between.

## Your turn

Twenty minutes now buys you five hours someday. Do it here, on a control
plane you're allowed to destroy.

`init` switched this lab's k3s to embedded etcd (if an earlier lesson hadn't),
created **`kubelings/treasure`** — pretend it's the only copy of something
that matters — and noted its UID and etcd's current cluster ID.

Run the whole drill, as root, in this order:

1. **Snapshot** etcd to `/backup/` while everything is still healthy, and
   verify the snapshot with `etcdutl snapshot status`.
2. **Cause the disaster:** `kubectl -n kubelings delete configmap treasure`
3. **Restore** from your snapshot and bring the control plane back.
4. Confirm `treasure` is there again.

The order is load-bearing: snapshot *before* you break things, or you'll
restore a world that never had the ConfigMap in it.

The check verifies two independent things — that etcd is running a restored
cluster (its cluster ID changed), and that `treasure` came back as the *same
object*, not a lookalike you typed in again.

<!-- d2:snapshot -->
<!-- /d2:snapshot -->

<figure class="lesson-diagram">
<img src="/diagrams/etcd-backup-restore-snapshot.svg" alt="etcd-backup-restore snapshot diagram" loading="lazy">
</figure>

