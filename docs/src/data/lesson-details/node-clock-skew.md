> **Root on the node.** You'll find a node's system clock far off and put it
> right — `date`, the service journal, root. There's no clock to skew inside
> the kubectl sandbox; this needs a machine. The lab terminal runs as
> `learner`; `su -` (password `kubelings`) gives you root.

## The failure that looks like broken certs but isn't

A node goes `NotReady`, and the kubelet's journal (`journalctl -u kubelet`,
or `journalctl -u k3s` on k3s) is full of:

```
x509: certificate has expired or is not yet valid
```

Your first instinct is a cert problem — did something expire, is rotation
broken (7.12)? But every certificate is fine. The problem is the *clock*.
Certificate validity is a pair of timestamps, `notBefore` and `notAfter`, and
"is this cert valid?" is answered by comparing them to **the local clock**.
Skew the clock far enough and a perfectly good cert reads as expired (clock too
far forward) or not-yet-valid (clock too far back) — on that node only.

TLS, ServiceAccount tokens (their `exp`/`nbf` claims), and log ordering all
assume clocks across the cluster are close. A node whose clock has drifted
minutes-to-days out isn't just inaccurate — it's **cryptographically
untrusted**, because it can't agree with anyone else about whether a credential
is currently valid. Time is a security input, not just a display value.

## Why nodes keep time, and how it breaks

Nodes run a time-sync daemon — **chrony** (`chronyd`) or
**systemd-timesyncd** — that disciplines the clock against upstream NTP servers,
correcting the small constant drift of any hardware clock. Skew happens when
that breaks: the daemon is stopped or misconfigured, NTP egress is firewalled,
a VM resumes from a long pause, or someone hand-sets the clock and disables
sync. Left uncorrected, drift accumulates until it crosses something's
tolerance — and TLS has very little.

## Diagnosing and fixing

```sh
date                 # the node's current wall-clock time — is it obviously wrong?
timedatectl          # Local time, whether NTP is enabled, and sync status
journalctl -u kubelet -n 30 --no-pager    # x509 expired/not-yet-valid errors
```

The fix is to restore synchronisation, not to hand-set the clock once (that
just drifts again):

```sh
timedatectl set-ntp true              # re-enable time synchronisation
systemctl restart chronyd             # (or systemd-timesyncd) start the daemon
chronyc makestep                      # chrony: step the clock to correct NOW,
                                      # instead of slewing slowly toward it
```

`chronyc makestep` matters when the skew is large: chronyd normally *slews*
(adjusts gradually) to avoid jumping time backwards on a running system, but a
400-day error would take forever to slew out. `makestep` forces an immediate
correction. Once the clock is right, the kubelet's next TLS handshake succeeds
and the node returns to `Ready` on its own.

## This lab has no time daemon

This lab VM gets its clock from the hypervisor at boot and runs no chrony or
timesyncd (and no D-Bus, so `timedatectl` can't talk to anything). That's the
"someone hand-set the clock" case with nothing to put it back, so you step it
yourself, once, from an authoritative source. A handy one that doesn't need
TLS — which is exactly what a skewed clock breaks — is the `Date:` header of
any plain-HTTP web server:

```sh
curl -sI http://deb.debian.org | grep -i '^date'      # the real time, per that server
date -s "$(curl -sI http://deb.debian.org | sed -n 's/^[Dd]ate: //p')"
```

That's good to a second or so, plenty for TLS. On a real node it's only the
emergency step; the fix that lasts is a running sync daemon.

## Your turn

`init` pushed this node's clock ~400 days into the past — before every
certificate the cluster issued. The kubelet now sees the cluster's certs as
not yet valid and can't authenticate, and neither can your `kubectl`.

Repair it:

1. Get root (`su -`) and confirm the skew — `date` — and the resulting
   `x509` errors in `journalctl -u k3s`.
2. Step the clock to real time from an authoritative source.
3. Confirm the node is `Ready`.

The check requires the clock within two minutes of real time and the node
back to `Ready` — and because the check reaches the API over TLS, a
still-skewed clock can't pass it.

<figure class="lesson-diagram">
<img src="/diagrams/node-clock-skew-skew.svg" alt="node-clock-skew skew diagram" loading="lazy">
</figure>

