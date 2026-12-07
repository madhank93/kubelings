> **Root on the node.** A static pod is a file on a node that the kubelet
> runs without asking the API server — you need the node's filesystem as root.
> The lab terminal runs as `learner`; `su -` (password `kubelings`) gives you root.

## The pod nobody scheduled

Everything you've run so far went through the front door: `kubectl` → API
server → scheduler picks a node → kubelet runs it. A **static pod** skips all of
that. The kubelet on a node watches a directory — its `staticPodPath`,
`/etc/kubernetes/manifests/` on kubeadm nodes — and runs any pod manifest it
finds there, directly. No API server involved to *start* it. No scheduler to place it (it's
pinned to that node by definition). If the pod dies, that node's kubelet
restarts it.

You've been standing on static pods this whole module. `kube-apiserver`, `etcd`,
`kube-controller-manager`, `kube-scheduler` on a kubeadm control plane are all
static pods — which is exactly why 11.3 and 11.4 fixed the control plane by
*editing files*, not running `kubectl`. The kubelet can bring up the API server
because it doesn't need the API server to do it. That bootstrap chicken-and-egg
is the reason static pods exist.

This lab runs **k3s**, which starts its control plane in-process rather than
as static pods — but its embedded kubelet still watches a manifest
directory: `/var/lib/rancher/k3s/agent/pod-manifests/`. Same mechanism,
different path. On any node, the kubelet's own config tells you where to
look (`staticPodPath` in its config file, or the `--pod-manifest-path` flag).

## The mirror pod: how it shows up in kubectl

A static pod runs whether or not the API server is reachable — but once the API
*is* up, the kubelet publishes a **mirror pod**: a read-only copy of the static
pod, so it's visible to `kubectl get pods` and monitoring. Two tells make a
mirror pod recognisable:

- **Its name carries the node**: a static pod `web` on node `lab` appears as
  `web-lab`. The kubelet appends the node name so mirrors from different
  nodes don't collide.
- **It's read-only and file-sourced.** `kubectl delete pod web-lab` deletes
  only the mirror — the kubelet recreates it immediately from the file on disk
  (you saw this exact behaviour in the cloud-only cert-rotation lesson). Its
  annotation `kubernetes.io/config.source: file` marks where it really came
  from. To actually stop a static pod, you move its manifest out of the
  directory.

## Writing one

The manifest is an ordinary pod spec — the kubelet just wants a `Pod`:

```yaml
# /var/lib/rancher/k3s/agent/pod-manifests/web.yaml
apiVersion: v1
kind: Pod
metadata:
  name: web
  namespace: default
spec:
  containers:
  - name: web
    image: docker.io/rancher/mirrored-pause:3.10.2
```

Save it and the kubelet notices within a second or two, starts the container,
and — as soon as it can reach the API — creates `web-lab`. No `kubectl
apply`; the file *is* the source of truth. `crictl ps` on the node shows the
container running even before the mirror appears.

`docker.io/rancher/mirrored-pause:3.10.2` is k3s's own sandbox image, already
on the node, and starts instantly, which makes it the reliable choice here;
any image that starts and stays up works.

## Your turn

As root on the node (`su -`), author a static pod:

1. Write a pod manifest to `/var/lib/rancher/k3s/agent/pod-manifests/web.yaml` — name `web`,
   namespace `default`, one container that starts and stays up.
2. Watch the kubelet pick it up: `crictl ps | grep web`.
3. Confirm the mirror `web-lab` is `Running` in the API.

The check verifies `web-lab` is `Running` **and** file-sourced — proving
it's a genuine static pod the kubelet owns, not a pod you created through the
API.

<figure class="lesson-diagram">
<img src="/diagrams/static-pod-create-manifest.svg" alt="static-pod-create manifest diagram" loading="lazy">
</figure>

