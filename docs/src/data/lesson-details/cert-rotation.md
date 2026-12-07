> **Root on the node.** Certificate rotation runs as root on the server
> node, against the PKI files on its disk. This lab is a single k3s server:
> `su -` (password `kubelings`) gives you root. The runbook covers kubeadm
> and k3s side by side; the drill at the bottom is the k3s one, for real.

## The failure mode with a due date

Every arrow in the M7 architecture — kubectl→apiserver,
apiserver→kubelet, apiserver→etcd, scheduler→apiserver — is mTLS, backed by
certificates the installer generated: `/etc/kubernetes/pki/` on kubeadm,
`/var/lib/rancher/k3s/server/tls/` on k3s. Both use the same lifetimes:

- **leaf certificates: 1 year**
- **CAs: 10 years**

Day 366 on a cluster whose leaves were never renewed:

```
Unable to connect to the server: x509: certificate has expired or is not yet valid
```

kubectl locked out, controllers can't talk to the apiserver, kubelets fail
their heartbeats, nodes drift NotReady — while every workload pod keeps
serving (they don't use this PKI). A control-plane-only outage that was
scheduled the day the cluster was born. It's a postmortem cliché for a
reason.

The accidental saves: `kubeadm upgrade` (M8.7) **renews all certs as a side
effect**, and k3s **renews any leaf that's expired or within 120 days of
expiry every time it starts**. Clusters that get upgraded or restarted at
least a few times a year never notice. Clusters that "just run" for a year
straight are exactly the ones that hit day 366.

## The runbook

**1 · Check — put this in monitoring, not in memory:**

```sh
kubeadm certs check-expiration          # kubeadm
k3s certificate check --output table    # k3s
```

```
FILENAME                    SUBJECT                    USAGES       EXPIRES                RESIDUAL TIME   STATUS
client-admin.crt            system:admin               ClientAuth   Dec 05, 2027 17:23 UTC 1 year          OK
client-admin.crt            k3s-client-ca@1796495028   CertSign     Dec 02, 2036 17:23 UTC 10 years        OK
serving-kube-apiserver.crt  kube-apiserver             ServerAuth   Dec 05, 2027 17:23 UTC 1 year          OK
…
```

Each leaf is listed with the CA that signed it (`CertSign`). Two lifetimes,
two problems: leaves are the yearly chore (this page); CA expiry at year 10
is a genuinely painful cluster-wide re-trust — calendar it the day you
build anything long-lived.

**2 · Renew** — re-sign the leaves with the existing CA. Clients trust the
CA, not the leaf, so nothing else needs to change:

```sh
kubeadm certs renew all                 # kubeadm: rewrites the files in place

systemctl stop k3s                      # k3s: the documented sequence
k3s certificate rotate                  #   backs the leaves up, deletes them
systemctl start k3s                     #   new leaves are issued at startup
```

The two tools split the work differently. `kubeadm certs renew` writes new
files and leaves the running static pods alone. `k3s certificate rotate`
writes *nothing new*: it moves the current leaves to a dated backup
(`/var/lib/rancher/k3s/server/tls-<timestamp>/`) and k3s issues fresh ones
the next time it starts. Either way, the files on disk and the certs in
memory are two separate things until something restarts.

**3 · Restart the consumers.** Renewed files on disk ≠ renewed certs in
memory. A process reads its certificate at startup and serves that one
until it restarts:

```sh
# kubeadm: force the kubelet to recreate the control-plane static pods
mv /etc/kubernetes/manifests/*.yaml /tmp/manifests/ && sleep 20 \
  && mv /tmp/manifests/*.yaml /etc/kubernetes/manifests/

# k3s: every control-plane component lives in the one k3s process
systemctl restart k3s
```

**4 · Refresh the humans.** Admin kubeconfigs embed a client certificate.
kubeadm rewrites `/etc/kubernetes/admin.conf` on renewal, so every copy
of it — your `~/.kube/config`, operators' laptops — is now stale and must be
copied again. k3s rewrites `/etc/rancher/k3s/k3s.yaml` when it starts; this
lab's `~/.kube/config` is a symlink to it, so it follows along, but any
*copy* goes stale the same way (M4.11: kubeconfigs are standing credentials
with lifetimes).

**5 · Verify:** the check command shows a year of residual time again, and
`kubectl get nodes` answers.

On HA (7.11): repeat per control-plane node — each has its own leaf
certificates — one node at a time, the same discipline as any control-plane
change.

## The one thing that does auto-rotate

On kubeadm, **kubelet client certs** rotate themselves: the kubelet requests
a new cert via the CSR API before expiry (`rotateCertificates: true`, the
TLS-bootstrap flow from 7.10 join, repeating forever). That's why
`check-expiration` doesn't list kubelet certs. Verify a node's rotation is
alive:

```sh
ls -l /var/lib/kubelet/pki/           # kubelet-client-current.pem → dated file
kubectl get csr | tail                # the paper trail, Approved,Issued
```

k3s does this differently: its supervisor issues the kubelet's client and
serving certificates directly (no CSR objects), and they're in `k3s
certificate check`'s table, renewed by the same start-time rule as the rest.

## If you're reading this after day 366

Locked out — kubectl can't authenticate to renew anything's trust? The
renewal itself never needed the API: `kubeadm certs renew all` and `k3s
certificate rotate` work directly on the files as root on the node. Restart
the control plane, refresh the kubeconfigs, and the cluster comes back with
no data loss. Expired certs are a lockout, not a corruption — etcd (7.6)
never stopped holding your state. Breathe first: renew, restart, refresh.

## Takeaway

- Leaves live 1 year, CAs 10 — both expiries are appointments; put the check
  command in monitoring (alert < 30d).
- Renew = re-sign + **restart the control plane** + refresh admin
  kubeconfigs; forgetting either half is the classic incomplete fix.
- Upgrades and restarts renew as a side effect — regular ones make this page
  a non-event; frozen clusters make it a 3 a.m. one.
- CKA loves exactly this on kubeadm: `check-expiration` output reading,
  `renew`, which components restart, where admin.conf comes from.

## Your turn

Nothing is broken — this is the drill, run on a real control plane before the
day you have to run it at 3 a.m.

`init` recorded two timestamps: when the API server certificate **on disk**
(`/var/lib/rancher/k3s/server/tls/serving-kube-apiserver.crt`) expires, and
when the certificate kube-apiserver is **actually serving** expires (on its
own port, 6444, behind k3s's 6443). Today they're identical. Make both of
them later:

1. Look at what you have: `k3s certificate check --output table`
2. Rotate the leaves.
3. Make the running control plane actually *use* them.
4. Make sure `kubectl` still works afterwards.

The check tests those last three separately, and will tell you which one
you've skipped.

<!-- d2:pki -->
<!-- /d2:pki -->

<figure class="lesson-diagram">
<img src="/diagrams/cert-rotation-pki.svg" alt="cert-rotation pki diagram" loading="lazy">
</figure>

