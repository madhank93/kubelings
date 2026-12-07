> **Root on the node.** You'll drive `etcdctl` and `etcdutl` against a real
> etcd backend — defragmentation, quota, alarm management — on a control
> plane you own. This lab is a single k3s server with embedded etcd; `su -`
> (password `kubelings`) gives you root.

## The failure that quietly stops every write

7.6 was losing etcd. This is a subtler etcd emergency: etcd is *up* and
healthy, and the entire cluster has gone **read-only**. On a kubeadm cluster
that looks half-alive: `kubectl get` works fine, while new pods won't
schedule, `kubectl apply` errors and controllers can't update status — which
is what makes it so confusing.

The cause is etcd's **backend quota**. etcd caps the size of its on-disk
database (`--quota-backend-bytes`, default 2 GiB). Cross it and etcd raises a
cluster-wide **`NOSPACE`** alarm — `mvcc: database space exceeded` — and
refuses all writes until you clear it. It's a guardrail: a full backend that
kept accepting writes would corrupt, so etcd stops first.

On **k3s** it's louder. etcd runs inside the `k3s` process, and k3s writes to
the datastore as it starts (its bootstrap data, leader-election Leases). With
NOSPACE armed, those writes fail and k3s exits; systemd restarts it, and it
exits again. The read-only datastore becomes a **crash-looping control
plane** — no `kubectl` at all.

## Why the backend fills: MVCC history

etcd is multi-version. Every write creates a new **revision**; old revisions
aren't deleted, they accumulate. A busy cluster — lots of updates to the same
objects (leases, endpoints, node status) — piles up revision history fast. The
*logical* keyspace is small, but the *physical* backend is large because it's
holding every past version.

That gives you the two-step fix, and it's important they're different
operations:

- **Compaction** discards revision history older than a point — it frees space
  *inside* etcd's logical view, but the file on disk doesn't shrink. (The API
  server compacts on its own every five minutes, which is why most clusters
  never think about it.)
- **Defragmentation** actually rewrites the backend file and returns the freed
  pages to the filesystem. This is what shrinks `dbSize`.

Compact without defrag and the disk is still full. Defrag without compact and
there's little to reclaim. You do both.

## The NOSPACE runbook

With etcd up, everything runs through `etcdctl` and its three cert flags
(7.6's shape). On k3s, as root on the server:

```sh
C=/var/lib/rancher/k3s/server/tls/etcd
E() { etcdctl --endpoints=https://127.0.0.1:2379 --cacert=$C/server-ca.crt \
  --cert=$C/server-client.crt --key=$C/server-client.key "$@"; }

# is it armed, and how big is the backend?
E alarm list                       # "memberID:... alarm:NOSPACE"
E endpoint status -w table         # DB SIZE, IN USE, QUOTA columns

# 1 · compact away old revisions (use the current revision)
REV=$(E endpoint status -w json | grep -o '"revision":[0-9]*' | head -1 | cut -d: -f2)
E compact "$REV"

# 2 · defragment — rewrites the file, returns space to disk
E defrag --command-timeout=60s

# 3 · disarm the alarm — LAST
E alarm disarm
```

(kubeadm: the same commands, with etcd's certs from `/etc/kubernetes/pki/etcd/`,
run where `etcdctl` lives — often `kubectl exec` into the etcd pod.)

**Order matters, and disarm is last.** The alarm is a latch: disarming it while
the backend is still over quota just re-arms on the very next write. You reclaim
space *first*, confirm `dbSize` dropped, and only then disarm.

And if the backend is legitimately large — the quota is genuinely too small for
the cluster — reclaiming isn't enough. You raise the quota to a sane value: a
static-pod edit of `--quota-backend-bytes` in `etcd.yaml` on kubeadm, or an
`etcd-arg` entry in the k3s config plus a restart. Defrag buys you room;
right-sizing keeps you out of the alarm.

### When the control plane can't stay up

On k3s with NOSPACE armed there is no running etcd to point `etcdctl` at. Two
things make the runbook work anyway:

- **`etcdutl` works offline.** With k3s stopped, `etcdutl defrag --data-dir
  /var/lib/rancher/k3s/server/db/etcd` rewrites the backend file directly —
  no server, no certs.
- **k3s clears NOSPACE when it starts.** If the backend is back under quota,
  the startup disarms the alarm itself (`NOSPACE disarmed successfully` in the
  journal). If it's still over quota, the next write re-arms it and the loop
  continues — so right-size the quota before you start it again.

Once k3s is back, run the online runbook above to compact and confirm.

## Your turn

`init` set etcd's quota below its current size. k3s tripped `NOSPACE` on its
own startup writes and is now crash-looping.

Clear it, as root:

1. Confirm what's happening — `systemctl status k3s`, then `journalctl -u
   k3s | grep -i 'space exceeded'`. Find the quota under `/etc/rancher/k3s/`.
2. Stop k3s and **defragment** the backend offline with `etcdutl`.
3. The quota `init` set is too small to stay under — raise it to a sane value
   (or remove it: the default is 2 GiB).
4. Start k3s, then confirm with `etcdctl alarm list` (empty) and `etcdctl
   endpoint status -w table`; compact and defrag online too, if you like.

The check writes a probe object and confirms it sticks *without* re-arming
NOSPACE — so clearing the alarm while leaving the quota too small won't pass.
(Rebooting the lab also clears the low quota, so a lab left broken still comes
back.)

<!-- d2:nospace -->
<!-- /d2:nospace -->

<figure class="lesson-diagram">
<img src="/diagrams/etcd-defrag-nospace.svg" alt="etcd-defrag nospace diagram" loading="lazy">
</figure>

