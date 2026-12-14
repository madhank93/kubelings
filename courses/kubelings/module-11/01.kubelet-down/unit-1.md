---
kind: unit
title: "kubelet down: the node is only as healthy as its host"
name: kubelet-down-unit
---


> **Root on the node.** This fault lives in the node's config files — below
> the API, outside what `kubectl` can see. You'll diagnose the kubelet the way
> you would on a pager: `systemctl`, `journalctl`, fix, restart. The lab
> terminal runs as `learner`; `su -` (password `kubelings`) gives you root.

## The one process the control plane can't restart for you

Every other lesson so far, the cluster could self-heal: a crashed pod gets
recreated, a drained node's work reschedules. The kubelet is where that stops.
It is the agent that *makes* a node a node — it registers with the API server,
posts the `Ready` condition, pulls images, and drives the CRI to run
containers. Nothing in the control plane can start it, because starting it is
the host's job, not the cluster's.

So when the kubelet is down, you see the symptom from `kubectl` — `node-01
NotReady`, its pods stuck `Terminating` or `NodeLost` — but the *fix* is not a
`kubectl` command. It's `ssh`, `systemctl`, `journalctl`. M8's node-notready
lesson taught you to read the symptom. This is the failure it was pointing at.

## What NotReady actually means

The node's `Ready` condition is a lease the kubelet renews. Stop renewing and,
after `node-monitor-grace-period` (~40s), the node controller flips the node to
`NotReady`; after `pod-eviction-timeout` the pods are marked for eviction. The
control plane is reacting correctly to silence — it has no way to tell "kubelet
crashed" from "node caught fire." That ambiguity is the whole point: **a node
going NotReady tells you a node stopped talking, never why.** The why is always
on the host.

## Reading the host like an operator

Two commands answer almost every kubelet-down page:

```sh
systemctl status kubelet        # active? failed? what was the last exit code?
journalctl -u kubelet -n 40 --no-pager   # WHY it exited — the actual error
```

`status` tells you the state; `journalctl` tells you the reason. A kubelet that
`activating (auto-restart)` in a tight loop is failing at startup — and startup
failures are almost always **config**: a flag it doesn't recognize, a cert it
can't read, a `--config` file that won't parse, a container runtime endpoint
it can't reach. The journal names it on the line right before the exit.

The kubelet's command line is assembled by systemd: kubeadm's drop-in
(`/usr/lib/systemd/system/kubelet.service.d/10-kubeadm.conf`) builds the
`ExecStart` and sources extra flags from an environment file — on kubeadm,
`KUBELET_EXTRA_ARGS` in `/etc/default/kubelet`. That file is the sanctioned
place to add a kubelet flag, and so it's exactly where a well-meaning "just add
one flag" change becomes a node outage: one bad flag there and the kubelet
won't parse its own command line.

## The same failure on k3s

This lab runs **k3s**, which doesn't ship a separate `kubelet` unit. The
kubelet runs *inside* the `k3s` process, so its log is `journalctl -u k3s`
and its extra flags come from the k3s config — `kubelet-arg` in
`/etc/rancher/k3s/config.yaml`, or `kubelet-arg+` (append, don't replace) in
a drop-in under `/etc/rancher/k3s/config.yaml.d/`. Same sanctioned place for
"just one flag", same way to take a node out.

One difference matters for what you'll see. When the kubelet exits, k3s exits
with it. On a k3s worker that only takes the node NotReady; on this lab's
single node it's also the server, so the API goes down too and `kubectl`
answers `connection refused`. The containers keep running either way — only
their supervisor is gone.

## Your turn

`init` planted the classic version of this outage: a config drop-in that hands
the kubelet a flag the binary doesn't understand. k3s now dies at startup and
systemd keeps restarting it.

Bring it back:

1. Get root (`su -`) and find out why the kubelet won't start — `systemctl
   status k3s`, then `journalctl -u k3s`. Read the error, don't guess.
2. Find the bad flag under `/etc/rancher/k3s/`, remove it, and restart k3s.
3. Confirm the node reports `Ready` again.

The check verifies the *cause* is gone, not just the symptom: the bad flag
must be removed from the config, k3s running, and the node Ready. (Rebooting
the lab also clears the break, so a lab left broken still comes back.)

<!-- d2:agent -->
```text
          ┌────────────────┐              
          │kubelet stopped │              
          │                │              
          └────────────────┘              
                │    │                    
         ┌──────┘    │                    
         │           │                    
         │   runtime untouched            
  no status posts    │                    
         │           │                    
         ▼           ▼                    
 ┌──────────────┐  ┌─────────────────────┐
 │node NotReady │  │containers still run │
 │              │  │                     │
 └──────────────┘  └─────────────────────┘
```
<!-- /d2:agent -->

<details>
<summary>Hint</summary>

`journalctl -u k3s -n 200 --no-pager | grep -i 'kubelet'` prints the startup
error verbatim — it will name a flag it doesn't recognize. That flag isn't in
the kubelet's own config file; it's being handed to the process as an extra
command-line arg, and on k3s those come from the server config.

See what's feeding the command line:

```sh
systemctl cat k3s                         # ExecStart flags
grep -rn 'kubelet-arg' /etc/rancher/k3s/  # config file + drop-ins
```

A drop-in under `/etc/rancher/k3s/config.yaml.d/` carries the bad flag and
nothing else, so delete it (or delete the flag *and* its now-empty
`kubelet-arg+:` key). Then `systemctl restart k3s` — k3s does not watch its
config.

Give the kubelet a few seconds after k3s starts to post its `Ready` status
before you re-check the node.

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
su -                                        # password: kubelings

# 1 · read WHY it won't start — the journal names the flag
systemctl status k3s                        # activating (auto-restart) = crash loop
journalctl -u k3s -n 200 --no-pager | grep -m1 'unknown flag'
#   -> failed to parse kubelet flag: unknown flag: --kubelings-nonexistent-flag

# 2 · find where the flag comes from — the k3s config drop-ins
grep -rn 'kubelings-nonexistent-flag' /etc/rancher/k3s/

# 3 · remove it (the drop-in holds nothing else) and restart
rm /etc/rancher/k3s/config.yaml.d/40-kubelet-extra-args.yaml
systemctl restart k3s

# 4 · confirm it's healthy and the node is back
systemctl is-active k3s
kubectl get nodes
```

`kubelet-arg` is where k3s expects operator-added kubelet flags — the
counterpart of kubeadm's `KUBELET_EXTRA_ARGS` — which is why one typo there
takes the node down, and why the fix is in the config, not the unit file.

</details>

## Root cause, restated

The kubelet is the seam between the cluster and the host, and it fails on the
host's terms — a bad flag, an unreadable cert, a runtime socket that isn't
there. The tell is always the same: `NotReady` in `kubectl`, the reason in
the kubelet's service journal — `journalctl -u kubelet` on kubeadm,
`journalctl -u k3s` on k3s.

Three things to carry out of this drill:

- **NotReady is a symptom with one source of truth.** The API server can only
  report that a node went quiet. Every diagnosis starts with `systemctl status`
  and `journalctl` for the kubelet's service on the node itself.
- **Startup failures are config failures.** A kubelet that won't stay up is
  almost never "broken software" — it's a flag, a `--config` file, a cert path,
  or a CRI endpoint it can't use. The journal line before the exit names it.
- **Know where the flags come from.** kubeadm sources `KUBELET_EXTRA_ARGS` from
  `/etc/default/kubelet` into the `ExecStart`; k3s reads `kubelet-arg` from
  `/etc/rancher/k3s/`. A restart re-reads them; a bad flag there crash-loops
  the kubelet until you clear it.
