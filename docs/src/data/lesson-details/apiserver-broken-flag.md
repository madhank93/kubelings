> **Root on the node.** You're going to take the API server down and bring it
> back — editing the k3s server config and reading the service journal while
> `kubectl` is dead. The lab terminal runs as `learner`; `su -` (password
> `kubelings`) gives you root on the node.

## The task the exam always includes

Somewhere in a CKA sitting you get a cluster where `kubectl` just hangs, and
the task is: fix it. It's the most disorienting failure in the whole exam
because your primary tool is the thing that's broken — no `kubectl get`, no
`kubectl describe`, no events. You have to diagnose the control plane from
*under* the control plane.

Where "under" is depends on how the cluster was built. On a kubeadm cluster
`kube-apiserver` is a **static pod** (7.4): the kubelet runs it from
`/etc/kubernetes/manifests/kube-apiserver.yaml`, and you read its crash with
`crictl logs`. This lab runs **k3s**, which packs the API server, scheduler,
controller-manager and kubelet into **one `k3s` process** managed by systemd.
The API server isn't a container here — `crictl ps` won't list it. The same
skill applies one level over: find the process's supervisor, read its log,
fix its configuration.

## Diagnosing with the API down

k3s takes the API server's flags from its server config:
`/etc/rancher/k3s/config.yaml` plus every file in
`/etc/rancher/k3s/config.yaml.d/`, merged in name order. Extra API server
flags go under `kube-apiserver-arg` — or `kube-apiserver-arg+` in a drop-in,
which appends to the list instead of replacing it. One bad flag — an unknown
one, or a valid one with an invalid value — and the API server exits at
startup, taking the whole k3s process with it. systemd's `Restart=always`
brings k3s back every few seconds, and it dies the same way: a crash loop.

With no API, you read the service directly:

```sh
systemctl status k3s                 # "activating (auto-restart)" = crash loop
journalctl -u k3s -n 200 --no-pager | grep -iE 'error|flag'
```

That log line is the whole answer: `unknown flag: --…`, or `invalid value
"…" for flag --…`, or a file it can't read. You don't guess — the journal
already caught the process's dying words. Then find where the flag lives:

```sh
grep -rn '<the flag>' /etc/rancher/k3s/
```

## Fixing it and restarting the server

Nothing watches the k3s config the way the kubelet watches a static-pod
directory, so nothing reloads on save: you fix the file, then restart the
service yourself.

Two habits that save you here:

- **Back up before you edit.** `cp` the file to `/root/` first, so a
  fat-fingered YAML edit doesn't turn one broken flag into a broken file.
- **Watch it come back with `systemctl`, not `kubectl`.** k3s tells systemd
  it's ready once its API answers, so `systemctl restart k3s` returns when
  the API is back — or fails fast if it isn't.

Mind the YAML: the flags are a list, one `- flag=value` per line. If you
remove the last item of a list, remove its key too — or the whole drop-in, if
it carries nothing else.

## Your turn

`init` added a flag `kube-apiserver` doesn't understand to the k3s server
config. k3s is crash-looping and `kubectl` fails.

Bring it back:

1. Get root (`su -`, password `kubelings`) and read why it's dying —
   `systemctl status k3s`, then `journalctl -u k3s`.
2. Find the bad flag under `/etc/rancher/k3s/` and remove it.
3. `systemctl restart k3s` and confirm the API is serving — `kubectl get
   nodes`.

The check confirms the bad flag is gone from the config **and** that
`/readyz` passes — a config edit that doesn't bring the API back doesn't
count. (Rebooting the lab also clears the break, so a lab left broken still
comes back.)

<!-- d2:staticpod -->
<!-- /d2:staticpod -->

<figure class="lesson-diagram">
<img src="/diagrams/apiserver-broken-flag-staticpod.svg" alt="apiserver-broken-flag staticpod diagram" loading="lazy">
</figure>

