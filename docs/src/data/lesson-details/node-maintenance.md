## The situation

A kernel patch is due on a node. Which one:

```sh
kubectl -n kubelings get configmap maintenance-target -o jsonpath='{.data.node}'
kubectl -n kubelings get pods -o wide
```

The target runs two tenants: the `node-agent` DaemonSet pod and the
`orders-batch` pod with scratch data on an `emptyDir`. In M2.11
(`pdb-blocks-drain`) a drain *hanging* was the problem to fix. This time
the drain is the job — done in the right order, with eyes open at each
refusal.

This lab is a **single-node** cluster, which makes the stakes plain: the
node you're draining is the only place any pod can run. Every evicted pod —
`orders-batch`, and CoreDNS and the other system pods with it — sits
`Pending` until you uncordon. On a real fleet the same evictions land on the
other nodes; here they wait, and that waiting is exactly what maintenance
without spare capacity looks like.

<figure class="lesson-diagram">
<img src="/diagrams/node-maintenance-sequence.svg" alt="node-maintenance sequence diagram" loading="lazy">
</figure>

## Your task

Read the target node into a variable first:

```sh
NODE=$(kubectl -n kubelings get cm maintenance-target -o jsonpath='{.data.node}')
```

1. **Cordon** — stop new arrivals before evicting current tenants:

   ```sh
   kubectl cordon $NODE
   kubectl get node $NODE     # Ready,SchedulingDisabled
   ```

   Cordon only flips `spec.unschedulable` — nothing is evicted. Running a
   bare cordon during an incident is a scalpel: the node keeps serving,
   the scheduler just stops adding to it.

2. **Drain — and read both refusals before flagging past them:**

   ```sh
   kubectl drain $NODE
   # error: cannot delete DaemonSet-managed Pods … node-agent-…
   # error: cannot delete Pods with local storage … orders-batch-…
   ```

   - The DaemonSet pod *can't* be rehomed — its whole job is "one per
     node", and its controller would recreate it immediately.
     `--ignore-daemonsets` means *leave it, I understand*.
   - The `emptyDir` dies with the pod — Kubernetes refuses to silently
     destroy data. `--delete-emptydir-data` is you signing for the loss.

   ```sh
   kubectl drain $NODE --ignore-daemonsets --delete-emptydir-data
   kubectl -n kubelings get pods -o wide    # orders-batch replacement: Pending
   ```

   The replacement `orders-batch` pod is a *new* pod (new name, new UID)
   with nowhere to go: the only node is cordoned. On a multi-node cluster it
   would already be Running on another node.

3. **Maintain** — the pretend patch. In this drill: label the node as the
   maintenance record:

   ```sh
   kubectl label node $NODE kubelings.dev/maintenance-done=true
   ```

4. **Uncordon** — reopen for business:

   ```sh
   kubectl uncordon $NODE
   kubectl -n kubelings get pods -o wide    # the replacement schedules now
   ```
