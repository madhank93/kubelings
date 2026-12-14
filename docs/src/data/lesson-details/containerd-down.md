> **Root on the node.** The container runtime is a host service — a process,
> a Unix socket, root. You'll watch the CRI vanish and put it back with
> `crictl`, `systemctl`, and the runtime's own log. The lab terminal runs as
> `learner`; `su -` (password `kubelings`) gives you root.

## The layer under the kubelet

Lesson 11.1 was the kubelet failing on its own terms. This one is the layer
directly beneath it. The kubelet doesn't run containers itself — it speaks the
**Container Runtime Interface** (CRI) over a Unix socket to a runtime, on
kubeadm nodes that's **containerd** at `/run/containerd/containerd.sock`.
containerd, in turn, calls `runc` to actually create the Linux namespaces and
cgroups.

Pull containerd out and the whole stack above it is blind: the kubelet's CRI
calls fail, no pod can be created or even torn down cleanly, and image pulls
stop. The node usually goes `NotReady` too, because a kubelet that can't reach
its runtime can't honestly report health. But the *cause* is one layer lower
than the kubelet — and you diagnose it from the runtime's own tools.

## crictl is your kubectl for the runtime

When the API path is broken or you're below it, `crictl` talks straight to the
CRI socket — the same socket the kubelet uses:

```sh
crictl ps                 # running containers, from the runtime's view
crictl images             # what's actually pulled on this node
crictl version            # smoke test: does the CRI answer at all?
```

If `crictl` returns *connection refused* or *no such file or directory* for
the socket, the runtime is down or listening somewhere else — that's your
signal to look at the service:

```sh
systemctl status containerd
journalctl -u containerd -n 40 --no-pager
```

Like the kubelet, containerd's common failure is startup config: a malformed
`/etc/containerd/config.toml`, a `--config` pointing at a file that isn't
there, a bad snapshotter or cgroup setting. The journal prints the parse or
open error and exits. A runtime that won't stay up is a runtime that couldn't
read its config.

## The same runtime on k3s

This lab runs **k3s**, which embeds containerd rather than installing it as
its own service. k3s starts `containerd` as a child process, with its socket
at `/run/k3s/containerd/containerd.sock` (`crictl` here is already pointed at
it), and it *generates* containerd's config on every start: it renders
`/var/lib/rancher/k3s/agent/etc/containerd/config.toml` itself, unless an
operator supplies a template beside it, `config.toml.tmpl`. That template is
the sanctioned way to customise the runtime — and so the place a bad change
lands.

Two consequences:

- containerd's own log isn't in the journal: it goes to
  `/var/lib/rancher/k3s/agent/containerd/containerd.log`. The journal only
  says `containerd exited`.
- When containerd exits, k3s exits with it. On this single-node lab that takes
  the API server down too, so `kubectl` fails as well — the diagnosis has to
  happen from the runtime side.

## Your turn

`init` added a containerd config template that renders invalid TOML.
containerd exits on startup, the CRI socket is gone, and k3s crash-loops.

Recover it:

1. Get root (`su -`) and confirm the runtime is the problem: `crictl ps`
   (connection refused), then `systemctl status k3s` and
   `journalctl -u k3s | grep -i containerd`.
2. Read containerd's own log for the error, find which file produced the bad
   config, fix or remove it, and restart k3s.
3. Confirm `crictl` talks to the CRI again and the node is `Ready`.

The check verifies the runtime is genuinely healthy: k3s active, `crictl`
connecting, and the node back to `Ready`. (Rebooting the lab also clears the
break, so a lab left broken still comes back.)

<figure class="lesson-diagram">
<img src="/diagrams/containerd-down-runtime.svg" alt="containerd-down runtime diagram" loading="lazy">
</figure>

