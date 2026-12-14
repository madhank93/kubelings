---
kind: unit
title: "cgroup driver mismatch: two managers, one hierarchy"
name: cgroup-driver-mismatch-unit
---


> **Root on the node.** This is a node-config fault in the kubelet's and
> containerd's own config files, fixed with `systemctl` on the host. The lab
> terminal runs as `learner`; `su -` (password `kubelings`) gives you root.

## One cgroup hierarchy, two things trying to own it

Every container's CPU and memory limits are enforced by Linux **cgroups**.
Something has to create those cgroups and write the limits — and on a
Kubernetes node, *two* components do cgroup work: the **kubelet** and the
**container runtime** (containerd). For that to be coherent, they must use the
same **cgroup driver** — the same convention for how cgroups are named and
nested.

There are two drivers:

- **`systemd`** — cgroups are managed as systemd units/slices. On any host
  where systemd is PID 1 (all of these), systemd expects to be the single
  writer of the cgroup tree, so this is the correct choice.
- **`cgroupfs`** — the kubelet/runtime manage cgroups directly via the cgroup
  filesystem, bypassing systemd.

Pick different drivers on the two components and you get **two cgroup managers
maintaining separate views of one hierarchy**. Modern kubelet + containerd are
tolerant enough that a mismatched node can keep running and even look `Ready` —
which is exactly what makes this dangerous. The Kubernetes docs are blunt that
the configuration is unsupported: resource accounting is split, and the failure
shows up later and under pressure — inconsistent limits and eviction accounting,
and instability when the node is stressed or restarts. A green node is not proof
the drivers agree; you have to look.

## Where each side is configured

- **kubelet**: `cgroupDriver:` in its config file (`/var/lib/kubelet/config.yaml`
  on kubeadm) or the `--cgroup-driver` flag. On k3s the flag comes from
  `kubelet-arg` in `/etc/rancher/k3s/config.yaml` or a drop-in under
  `/etc/rancher/k3s/config.yaml.d/`.
- **containerd**: `SystemdCgroup` under the runc runtime options in its
  `config.toml`. `SystemdCgroup = true` means systemd. On k3s that file is
  rendered at every start into `/var/lib/rancher/k3s/agent/etc/containerd/`,
  from `config.toml.tmpl` if an operator put one there. `crictl info | grep -i
  SystemdCgroup` shows the effective value.

The rule is simply: **both say systemd, or both say cgroupfs.** On a systemd
host you want both `systemd`. The mismatch usually appears exactly the way this
lesson stages it — someone changed one side (a containerd upgrade that reset
the config, a hand-edit to "fix" something) and forgot the other.

## Who wins when they disagree

Older kubelets simply used their own setting, so a mismatch meant two
conventions writing one tree. Recent kubelets — this lab's v1.37 included —
ask the runtime over the CRI which driver it uses and follow it; their own
`cgroupDriver` is only a fallback for runtimes that can't answer. The kubelet
says so at startup:

```
"Using cgroup driver setting received from the CRI runtime" cgroupDriver="cgroupfs"
```

So on a modern node the *runtime's* setting decides. A containerd left on
`cgroupfs` quietly takes the kubelet with it: pod cgroups land under
`/sys/fs/cgroup/kubepods/` instead of systemd's `kubepods.slice`, and systemd
is no longer the only manager of the tree — while the kubelet's config still
reads `systemd`.

## Detecting it

You can't rely on a symptom here — the node may be `Ready` and pods may run.
The reliable detection is to read both values and what the kubelet actually
chose:

```sh
grep -rn cgroup-driver /etc/rancher/k3s/                   # kubelet's setting
crictl info | grep -i SystemdCgroup                        # containerd's (true = systemd)
journalctl -u k3s --no-pager | grep 'cgroup driver setting' | tail -1   # what the kubelet used
```

If they disagree, that's the whole bug — no error will hand it to you. Align
them to `systemd` and restart. On kubeadm that's the component you changed
(kubelet, containerd, or both); on k3s both live in the `k3s` service.

## Your turn

`init` set this node's kubelet to `cgroup-driver=systemd` while a containerd
template moved runc to `SystemdCgroup = false`. The two disagree, and the node
still reads `Ready`.

Fix it:

1. Get root (`su -`) and confirm the mismatch — the kubelet's flag vs
   `crictl info | grep -i SystemdCgroup` — and read which driver the kubelet
   actually used.
2. Align **both to systemd** (the correct driver on this systemd host) and
   `systemctl restart k3s`.
3. Confirm the node is `Ready`.

The check requires no kubelet `cgroupfs` setting, containerd's effective
`SystemdCgroup = true`, and the node `Ready`. (Rebooting the lab also clears
the change.)

<!-- d2:driver -->
```text
    ┌──────────┐                                       
    │ kubelet  │─────systemd───┐                       
    │          │               └──▶┌──────────────────┐
    └──────────┘                   │limits unenforced │
 ┌─────────────┐               ┌──▶│                  │
 │ containerd  │────cgroupfs───┘   └──────────────────┘
 │             │                                       
 └─────────────┘                                       
```
<!-- /d2:driver -->

<details>
<summary>Hint</summary>

The two drivers must match. The kubelet side already says systemd; the runtime
doesn't — and the runtime is the side the kubelet follows:

```sh
grep -rn cgroup-driver /etc/rancher/k3s/                   # systemd
crictl info | grep -i SystemdCgroup                        # false  <- wrong
ls /var/lib/rancher/k3s/agent/etc/containerd/              # config.toml.tmpl
```

`config.toml` is regenerated from `config.toml.tmpl` on every k3s start, so
editing `config.toml` won't stick. Fix the template (`SystemdCgroup = true`)
or delete it so k3s renders its default, then `systemctl restart k3s`. Give
the node a few seconds to settle before you check.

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
su -                                                       # password: kubelings

# 1 · confirm the mismatch (the node may still read Ready)
grep -rn cgroup-driver /etc/rancher/k3s/                   # cgroup-driver=systemd
crictl info | grep -i SystemdCgroup                        # "SystemdCgroup": false
journalctl -u k3s --no-pager | grep 'cgroup driver setting' | tail -1
#   -> ... received from the CRI runtime" cgroupDriver="cgroupfs"

# 2 · put containerd back on systemd: drop the template, restart k3s
rm /var/lib/rancher/k3s/agent/etc/containerd/config.toml.tmpl
systemctl restart k3s

# 3 · confirm
crictl info | grep -i SystemdCgroup                        # true
kubectl get nodes
```

Here the kubelet's setting was the correct side, so only containerd moved. If
the kubelet had been set to `cgroupfs` instead, the fix would be the mirror
image: set `cgroup-driver=systemd` (or drop the flag) and restart.

</details>

## Root cause, restated

Two components manage cgroups on a node; they must agree on how.

- **kubelet and runtime must share one cgroup driver.** Disagreement splits
  resource accounting across two incompatible views of one hierarchy — the node
  gets unstable, not cleanly "off."
- **On a systemd host, the answer is systemd.** systemd wants to be the single
  cgroup writer, so both the kubelet (`cgroupDriver`) and containerd
  (`SystemdCgroup = true`) should say systemd.
- **On a modern kubelet, the runtime decides.** It takes its driver from the
  CRI, so a wrong `SystemdCgroup` silently overrides a correct kubelet config.
  Check the runtime, not just the kubelet.
- **The mismatch is a change-management bug.** It appears when one side is
  edited or upgraded and the other is forgotten — which is why "check both,
  align both" is the fix, every time.
