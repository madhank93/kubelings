---
kind: unit
title: "Encryption at rest: the full runbook"
name: encryption-at-rest-unit
---


> **Root on the node.** Wiring encryption means changing the API server's
> configuration as root on a control-plane node — outside the kubectl sandbox
> (M6.8 explains the confinement). This lab is a single k3s server with
> embedded etcd; `su -` (password `kubelings`) gives you root. Read the
> runbook (kubeadm and k3s side by side), then do it for real at the bottom.
> This is the deep dive behind survey §1 of `control-plane-hardening`, and
> etcd paths follow M7.6's backup runbook.

## The threat, restated in one command

On an unencrypted cluster, from a control-plane node (k3s cert paths shown;
kubeadm's are `/etc/kubernetes/pki/etcd/ca.crt`, `server.crt`, `server.key`):

```sh
C=/var/lib/rancher/k3s/server/tls/etcd
etcdctl --endpoints=https://127.0.0.1:2379 \
  --cacert=$C/server-ca.crt --cert=$C/server-client.crt --key=$C/server-client.key \
  get /registry/secrets/kubelings/db-creds | head -c 300 | tr -c '[:print:]\n' '.'
# …  s3cure-NEW-9917  ← your Secret, plaintext, in every etcd snapshot ever taken
```

RBAC guards the API; it does not guard the *disk*. Every backup (M7.6) is a
copy of every Secret unless the apiserver encrypts before writing.

## 1 · The EncryptionConfiguration file

On kubeadm you write it yourself: `/etc/kubernetes/enc/enc.yaml` on each
control-plane node (mode 0600, root-only). k3s writes and manages one for
you (next section) — same format, same semantics:

```yaml
apiVersion: apiserver.config.k8s.io/v1
kind: EncryptionConfiguration
resources:
  - resources: [secrets]
    providers:
      - aescbc:
          keys:
            - name: key1
              secret: <base64 of 32 random bytes>   # head -c 32 /dev/urandom | base64
      - identity: {}
```

**Provider order is the whole semantics:**

- **writes** always use the *first* provider — new Secrets become ciphertext
- **reads** try providers *in order* — `identity: {}` last means old
  plaintext Secrets stay readable during migration

Get the order wrong (`identity` first) and you've deployed encryption that
encrypts nothing — writes go through `identity`, i.e. plaintext.

Provider choice: `aescbc`/`secretbox` keep the key **on the node** — etcd
backups are now safe, but the node's filesystem is the new prize. **KMS v2**
is the production answer: envelope encryption, key lives in cloud
KMS/Vault, apiserver holds only a connection to a KMS plugin socket.

## 2 · Wire the apiserver

**kubeadm:** edit `/etc/kubernetes/manifests/kube-apiserver.yaml` (static pod
— the kubelet restarts it on save, ~30s of API unavailability per node):

```yaml
spec:
  containers:
    - command:
        - kube-apiserver
        - --encryption-provider-config=/etc/kubernetes/enc/enc.yaml
      volumeMounts:
        - {name: enc, mountPath: /etc/kubernetes/enc, readOnly: true}
  volumes:
    - name: enc
      hostPath: {path: /etc/kubernetes/enc, type: DirectoryOrCreate}
```

**k3s:** one setting in the server config, then a restart:

```yaml
# /etc/rancher/k3s/config.yaml.d/40-secrets-encryption.yaml
secrets-encryption: true
```

```sh
systemctl restart k3s
k3s secrets-encrypt status            # Encryption Status: Enabled, AES-CBC key
cat /var/lib/rancher/k3s/server/cred/encryption-config.json
```

That JSON is the EncryptionConfiguration k3s generated and passed to its
in-process API server with `--encryption-provider-config`: an `aescbc` key
first, `identity` last — exactly §1's shape. The key lives on the node in
`server/cred/`, so the node's disk is the new prize, as with any local key.

On HA clusters (7.11), roll one control-plane node at a time — same key on
every node. (k3s distributes its key through the datastore; kubeadm leaves
copying the file to you.)

## 3 · Prove it

```sh
kubectl -n kubelings create secret generic enc-canary --from-literal=k=v
etcdctl … get /registry/secrets/kubelings/enc-canary | head -c 120 | tr -c '[:print:]\n' '.'
# /registry/secrets/kubelings/enc-canary
# k8s:enc:aescbc:v1:aescbckey:…  ← provider + key name, then ciphertext
```

The `k8s:enc:aescbc:v1:<key name>` prefix names the provider and key that
encrypted this row — that's how reads pick a decryption path, and how you
audit migration progress.

## 4 · The migration everyone forgets

Enabling encryption touches **new writes only**. Existing Secrets sit in
plaintext until rewritten:

```sh
kubectl get secrets -A -o json | kubectl replace -f -
k3s secrets-encrypt reencrypt          # k3s's wrapper for the same rewrite
```

Run it after every key change too. Audit completeness by scanning etcd for
rows missing the `k8s:enc:` prefix.

## 5 · Key rotation (the lockout-free order)

1. Add `key2` **behind** `key1` (reads work for both, writes still `key1`);
   restart all apiservers.
2. Move `key2` first (writes now `key2`); restart all apiservers.
3. `kubectl get secrets -A -o json | kubectl replace -f -` — everything
   re-encrypts under `key2`.
4. Remove `key1`. Restart. Done.

(k3s automates this sequence as `k3s secrets-encrypt rotate-keys`.) Skip a
step on an HA cluster and an apiserver that only knows `key1` meets a
Secret written with `key2`: unreadable Secrets and a very bad afternoon.
**Never** remove a key that any row in etcd might still be encrypted with —
that's cryptographic data loss, no force-flag can help.

## Takeaway

- Provider *order* is policy: first = write key, list = read set, `identity`
  last during migration only.
- Local keys (`aescbc`) move the secret from etcd to the node; KMS v2 moves
  it off the machine entirely — prefer it anywhere real.
- Three commands to memorize: the etcdctl spot-check, the `replace -f -`
  migration, the prefix audit.
- CKS asks exactly this flow on kubeadm: config file → apiserver flag →
  etcdctl proof → migration. k3s hides the first two behind one setting; the
  proof and the migration are the same, and they're the parts people skip.

## Your turn

`init` created **`kubelings/db-creds`** with the password `s3cure-NEW-9917`,
and showed you that string sitting in etcd in the clear.

Encrypt it at rest, on this control plane, as root:

1. Turn on k3s's secrets encryption in the server config (§2) and restart
   k3s.
2. Look at what k3s generated: `k3s secrets-encrypt status` and
   `/var/lib/rancher/k3s/server/cred/encryption-config.json` — find the
   provider order from §1.
3. Re-encrypt what already exists (§4) — enabling encryption does **not**
   rewrite old rows.

The check requires all three: the Secret must still read back as
`s3cure-NEW-9917` through the API, **and** its raw etcd row must carry the
`k8s:enc:` prefix with no plaintext left in it.

<!-- d2:envelope -->
```text
     ┌───────────┐     
     │API server │     
     │           │     
     └───────────┘     
           │           
     before write      
           │           
           ▼           
 ┌────────────────────┐
 │encryption provider │
 │                    │
 └────────────────────┘
           │           
   ciphertext stored   
           │           
           ▼           
    ┌─────────────┐    
    │etcd on disk │    
    │             │    
    └─────────────┘    
```
<!-- /d2:envelope -->

<details>
<summary>Hint</summary>

The trap is step 3. After step 1, a *newly created* Secret is ciphertext —
but `db-creds` was written before encryption existed, so its etcd row is
untouched plaintext. That's why the check reads the raw row instead of
trusting the config.

```sh
kubectl -n kubelings get secrets -o json | kubectl replace -f -
```

If k3s doesn't come back after the config change:

```sh
systemctl status k3s
journalctl -u k3s -n 50 --no-pager | grep -iE 'error|encrypt'
```

(`k3s secrets-encrypt status` can answer with an internal error for a few
seconds while the server is still starting; ask again.)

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


## 1 · Turn it on

```sh
su -                                        # password: kubelings
mkdir -p /etc/rancher/k3s/config.yaml.d
echo 'secrets-encryption: true' >/etc/rancher/k3s/config.yaml.d/40-secrets-encryption.yaml
systemctl restart k3s                       # returns once the API answers
```

## 2 · Read what k3s generated

```sh
k3s secrets-encrypt status
sed 's/"secret":"[^"]*"/"secret":"…"/' /var/lib/rancher/k3s/server/cred/encryption-config.json
# …"providers":[{"aescbc":{"keys":[{"name":"aescbckey",…}]}},{"identity":{}}]
```

`aescbc` first, `identity` last: writes take the first provider, reads try
them in order. Reverse them and you've deployed encryption that encrypts
nothing.

## 3 · Migrate the existing rows

```sh
kubectl -n kubelings get secrets -o json | kubectl replace -f -
```

## 4 · Prove it

```sh
C=/var/lib/rancher/k3s/server/tls/etcd
etcdctl --endpoints=https://127.0.0.1:2379 \
  --cacert=$C/server-ca.crt --cert=$C/server-client.crt --key=$C/server-client.key \
  get /registry/secrets/kubelings/db-creds | head -c 120 | tr -c '[:print:]\n' '.'
# … k8s:enc:aescbc:v1:aescbckey:…   ← provider + key name, then ciphertext
```

`kubectl get secret db-creds -o yaml` still shows the value: the apiserver
decrypts on read. That's the whole point — encryption at rest is invisible
above the storage layer.

## Root cause, restated

RBAC is an *API* control. Anyone with a copy of an etcd snapshot — a backup
file, a stolen disk, a misconfigured object store — bypasses it entirely.
Encryption at rest is the only thing standing between a leaked backup and
every credential in the cluster. And because it only applies to writes, the
migration step is not an optimization; without it the Secrets you already
had are still exposed.

</details>
