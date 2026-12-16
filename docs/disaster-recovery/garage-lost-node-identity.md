# Garage: recover a storage node that lost its identity

This procedure replaces a Garage storage node that lost its disk. A lost disk means a lost metadata directory, so the pod starts with a new Garage node ID. The old ID still has a role in the layout, and the operator refuses to give the new ID a role.

The procedure follows "The identity was lost" in the garage-operator documentation (`docs/operations/maintenance-and-recovery.md`). On this cluster, the documented steps stop at five points. Each step below says which point it handles and why.

The procedure was first used on 2026-12-16 with garage-operator v0.9.9 and Garage v2.6.0.

## Terms

- Old ID: the Garage node ID that was on the lost disk. `status.nodeId` on the GarageNode still shows it.
- New ID: the Garage node ID that the replacement pod generated.
- Lost slot: the GarageNode and StatefulSet of the failed node, for example `garage-storage-0`.
- Healthy peer: a storage pod that is not the lost slot, for example `garage-storage-1-0`.
- Federated node: the external Garage node in zone eu-west-2. The GarageCluster lists it under `spec.remoteClusters`.

## Why the documented flow stops on this cluster

1. The operator identifies the replacement pod by its pod IP in `garage status`. The GarageCluster uses `publicEndpoint.loadBalancer.perNode: true`, so each node advertises its per-node LoadBalancer IP. The pod IP never matches. If the pod does not exist, the check passes.
2. Automatic drain requires `spec.replication.consistencyMode: consistent`.
3. The federated node is outside this Kubernetes cluster. The operator refuses to drain until you set `spec.layoutManagement.drain.unverifiedPeersPolicy: AssumeConsistent`.
4. With `AssumeConsistent`, the operator requires a total block-resync queue of exactly 0. CNPG WAL archiving writes to Garage all the time, so the queue never reaches 0 while S3 traffic continues.
5. The admission webhook allows the GarageNode DELETE only while the drain proof is complete. The proof becomes incomplete again as soon as S3 traffic starts again.

## Before you start

- Get the old ID from the GarageNode:

  ```sh
  kubectl -n storage get garagenode garage-storage-0 -o jsonpath='{.status.nodeId}{"\n"}'
  ```

- Get the new ID and the federated node ID. Run this command on a healthy peer:

  ```sh
  kubectl -n storage exec garage-storage-1-0 -c garage -- /garage status
  ```

- Make sure that the federated node runs in consistent mode. Its `garage.toml` must not set `consistency_mode`, or it must set `consistency_mode = "consistent"`. If the setting is absent, Garage uses `consistent`.
- Do not delete the PVCs of the lost slot. The parent GarageCluster gives them to the recreated slot at the end.
- Do not give the new ID a role. If it gets a role, the operator stops with `errUnsafeLayoutRoleRemoval`, and the recovery then needs a plan for two identities.

## Procedure

Flux applies every Git change in this procedure. Commit and push each change, then wait until the live object shows it.

### 1. Request the drain

Set both annotations on the GarageNode of the lost slot. Use the full old ID.

```sh
kubectl -n storage annotate garagenode garage-storage-0 \
  garage.rajsingh.info/drain=true \
  garage.rajsingh.info/acknowledge-lost-source=<old-id>
```

### 2. Remove the old role from the layout

Run these commands on a healthy peer. Never run them on the lost slot.

```sh
kubectl -n storage exec garage-storage-1-0 -c garage -- /garage layout remove <old-id>
kubectl -n storage exec garage-storage-1-0 -c garage -- /garage layout show
kubectl -n storage exec garage-storage-1-0 -c garage -- /garage layout apply --version <current version + 1>
```

### 3. Set consistent mode and the peer policy

This step handles stop points 2 and 3. Since 2026-12-17, both settings stay in `kubernetes/apps/storage/garage/cluster/garagecluster.yaml` all the time. Make sure that the file has them:

```yaml
  layoutManagement:
    autoApply: true
    minNodesHealthy: 2
    drain:
      unverifiedPeersPolicy: AssumeConsistent

  replication:
    consistencyMode: consistent
```

If you add a missing setting, commit and push the change. Flux then restarts the Garage pods one at a time. While the restarted node is down, writes stop for a short time.

Wait until both storage pods are Running again. Do not go to step 4 during the restart. During a restart, the operator can set the StatefulSet back to 1 replica.

### 4. Stop the pod of the lost slot

This step handles stop point 1. Scale the StatefulSet of the lost slot to 0:

```sh
kubectl -n storage scale sts garage-storage-0 --replicas=0
```

After the pod is gone, the operator fences the slot. From then on, the operator keeps the StatefulSet at 0.

If the StatefulSet goes back to 1 replica, the operator did not fence the slot yet. A change to the GarageCluster spec can cause this. Wait for the restart to finish, then scale to 0 again.

Make sure that the drain started. The GarageCluster must show a `status.storageDrain` with the old ID in `unavailableSourceNodeIds`:

```sh
kubectl -n storage get garageclusters.garage.rajsingh.info garage -o json | jq '.status.storageDrain'
```

### 5. Let the block repair run

The operator starts a block repair on every remaining node. Each resync queue goes up to about 200,000 entries and then goes down. After the scan, the operator waits about 10 minutes for Garage's delayed-resync interval.

If an error counter changes during this time, the operator starts the full scan again. To find the error blocks on a node, run this command on a healthy peer:

```sh
kubectl -n storage exec garage-storage-1-0 -c garage -- \
  /garage -h <node-id>@<node-rpc-address>:3901 block list-errors
```

If all error blocks show `RC 0`, no object refers to them, and you can retry them at once:

```sh
kubectl -n storage exec garage-storage-1-0 -c garage -- \
  /garage -h <node-id>@<node-rpc-address>:3901 block retry-now --all
```

The retry changes the error counter one more time. The operator then starts the scan one last time.

### 6. Stop S3 traffic

This step handles stop point 4. Wait until the DrainPrepared message on the GarageNode says `waiting for the block-resync queue to become empty`.

In `kubernetes/apps/storage/garage/cluster/ciliumnetworkpolicy.yaml`, remove the S3 ingress rule for port 3900. Keep the rules for ports 3901, 3902, and 3903. The `&anyns` YAML anchor is on the S3 rule. Copy its content into the admin API rule before you remove the S3 rule.

Commit and push the change. WAL archiving then fails, and Postgres keeps the WAL files locally and tries again. A scheduled base backup during this time fails.

Make sure that the rule is gone from the live policy:

```sh
kubectl -n storage get cnp np-x-a-garage -o json \
  | jq '[.spec.ingress[].toPorts[]?.ports[]?.port] | index("3900")'
```

The command must print `null`.

### 7. Wait for the drain proof

The queue goes to 0 in about 10 minutes. Then the GarageNode shows `DrainPrepared=True` with reason `PreparedForDeletion`. The GarageCluster shows `status.storageDrain.completedAt`.

```sh
kubectl -n storage get garagenode garage-storage-0 \
  -o jsonpath='{.status.conditions[?(@.type=="DrainPrepared")].reason}{"\n"}'
kubectl -n storage get garageclusters.garage.rajsingh.info garage \
  -o jsonpath='{.status.storageDrain.completedAt}{"\n"}'
```

If the queue does not go to 0, a client outside Kubernetes probably writes to the federated node. Stop that client too.

### 8. Delete the GarageNode while S3 is still stopped

This step handles stop point 5. Do not start S3 traffic again before this step is done.

```sh
kubectl -n storage delete garagenode garage-storage-0 --wait=false
```

If the webhook replies `terminal storage-drain timestamps are invalid`, the drain proof is not complete. Go back to step 7.

The parent GarageCluster then recreates the slot on the same PVCs. The new ID gets a role in the layout. Make sure that the new GarageNode is Ready and in the layout:

```sh
kubectl -n storage get garagenodes.garage.rajsingh.info
kubectl -n storage exec garage-storage-1-0 -c garage -- /garage layout show
```

### 9. Start S3 traffic again

Revert the change from step 6, then commit and push it. Make sure that the live policy has the port 3900 rule again. WAL archiving then continues with the WAL files that Postgres kept.

### 10. Keep the peer policy

Keep `drain.unverifiedPeersPolicy: AssumeConsistent` and `consistencyMode: consistent`. The operator cannot read the consistency mode of the federated node, and that node runs in consistent mode. If the federated node changes to a different mode, remove `AssumeConsistent`. The default policy is `Block`, and with `Block` every drain stops and waits for you.

## After the recovery

Garage moves data to the new node after the layout change. The resync queues on the storage nodes are high for some time and then go down. You do not have to do anything for this.

The new node can appear at its pod IP in `garage status` for some time. This does not affect the recovery.

## Move a healthy storage node to another Kubernetes node

Use this procedure to move a storage node that still has its identity, for example off talos-03. talos-03 is a VM on the TrueNAS host, and the federated node also runs on that host. A storage node on talos-03 puts both copies of its partitions on one machine.

The `garage.rajsingh.info/cycle` annotation does not work on this cluster. The webhook refuses it because of `publicEndpoint.loadBalancer.perNode`. The procedure below was used on 2026-12-16 for `garage-storage-0` and on 2026-12-17 for `garage-storage-1`.

### Rules

- Do not cordon a node. The descheduler (`RemovePodsViolatingNodeTaints`) then evicts the Garage pod, and the drain proof starts again. CNPG also switches over every primary on a cordoned node. If S3 is stopped at that time, the old primaries cannot archive their last WAL file. The databases then stay down until S3 traffic starts again.
- Do not change the GarageCluster spec during a drain. The webhook refuses every spec change while `status.storageDrain` exists, and Flux then fails the whole `garage-cluster` Kustomization. This also blocks a network policy change in the same Kustomization. The operator also does not expand PVCs during a drain. Push every spec change, for example a new volume size or affinity rule, before you set the drain annotation.
- Do not start a drain while a rebalance runs. A layout change, for example a new volume size, starts a rebalance of about 100,000 blocks. Wait until the resync queues are back to their usual 20 to 70.
- Do not switch over a CNPG primary while S3 is stopped. A switchover needs the old primary to archive its last WAL file.
- A deleted GarageNode comes back at once. The operator keeps the slots `garage-storage-0` to `garage-storage-<replicas-1>`. About 10 seconds after the delete, it creates the slot again, and the new node gets a layout role. The scheduler chooses the Kubernetes node for it.

### How the resync delay sets the S3 stop

Garage does not copy a block at once. It puts the block in the resync queue with a start time about 10 minutes later. During that time the queue length does not change and the resync workers show `Idle`. New WAL files from CNPG also go into the queue with this delay. The drain proof needs an empty queue on the drained node. So S3 must be stopped for one full delay interval before the copy ends.

On 2026-12-17 the drain of about 104,500 blocks (104G) took this time:

| Time (UTC) | Event |
| --- | --- |
| 22:27 | Drain annotation set. Layout version 50 removes the role. |
| 22:31 | S3 stopped. |
| 22:37 | Delay ends, the copy starts at about 240 blocks a second. |
| 22:44 | Queue at 0, `PreparedForDeletion`. |
| 22:46 | S3 started again. |

S3 was stopped for about 15 minutes. Stop S3 right after the drain starts. The copy waits through the delay anyway, so an earlier stop does not make the outage longer.

### Procedure

1. Make sure that `drain.unverifiedPeersPolicy: AssumeConsistent` is in `garagecluster.yaml`, as in step 3 of the procedure above.
2. Make sure that the receiving storage node has room for the data of the drained node. During the drain, one storage node in eu-west-1 holds all the eu-west-1 copies.
3. Set the drain annotation on the GarageNode. Do not set `acknowledge-lost-source`.

   ```sh
   kubectl -n storage annotate garagenode <slot> garage.rajsingh.info/drain=true
   ```

4. To make the copy faster, change the resync settings on the node that you drain. Run this on a healthy peer:

   ```sh
   kubectl -n storage exec garage-storage-1-0 -c garage -- /garage worker set -a resync-worker-count 4
   kubectl -n storage exec <slot>-0 -c garage -- /garage worker set resync-tranquility 1
   ```

   `garage status` on a peer shows only the nodes in the layout. To see the queue of the drained node, run `garage stats` in its own pod. `garage worker list` shows whether the workers are busy or wait for the delay.

5. Stop S3 traffic, as in step 6 above.
6. Wait for `DrainPrepared=True` with reason `PreparedForDeletion`.
7. Start S3 traffic again, as in step 9 above.
8. If the target Kubernetes node is not certain, add a `PreferNoSchedule` taint to the node that you do not want. The descheduler and CNPG ignore this taint. The taint is a preference only.

   ```sh
   kubectl taint node talos-03 garage-move=true:PreferNoSchedule
   ```

9. Delete the GarageNode and its two retained PVCs. If you keep the PVCs, the operator gives them to the new slot, and their volumes keep the new pod on the old Kubernetes node.

   ```sh
   kubectl -n storage delete garagenode <slot> --wait=false
   kubectl -n storage delete pvc data-<slot>-0 metadata-<slot>-0 --wait=false
   ```

   On 2026-12-16 the delete was done while S3 was stopped. On 2026-12-17 it worked with S3 open, 20 minutes after S3 started again. At that time the old pod was not running. If the webhook refuses the delete, stop S3 again and wait for the drain proof.

10. Make sure that the new pod and its PVCs are on the correct Kubernetes node. If the new pod is on the wrong node, do this procedure again for the new node. The new node is empty, so its drain is short.
11. If you added a taint, remove it.
12. When no drain is active, add or change the node affinity rule in `spec.storage.affinity` as necessary. If you want the earlier resync settings, set them back.

## Rebuild the disks under a storage node

In this case, a Kubernetes node keeps its storage node, but its `miroir-local` volumes are wiped. An example is a move of `miroir-local` to another disk. It was used on 2026-12-17 for talos-02. See `docs/maintenance/talos-move-miroir-local.md` for the full node procedure.

1. Drain the storage node on that Kubernetes node: do steps 1 to 7 of "Move a healthy storage node". Do not delete the GarageNode yet. If you delete it before the rebuild, the operator creates the slot again at once, on the disk that you wipe next.
2. Rebuild the Kubernetes node. The drained pod comes back with blank volumes, and miroir refuses to mount them (`was formatted before but ... reads blank`). The pod stays in `ContainerCreating`. The drained node has no role, so this does not affect Garage.
3. Delete the GarageNode and its two PVCs, as in step 9 of "Move a healthy storage node". The topology spread rule puts the new slot on the rebuilt node, because the other storage node already has a pod.
4. Make sure that the new PVCs are bound to the rebuilt node and that the new node ID has a role:

   ```sh
   kubectl -n storage get pvc -o wide | grep <slot>
   kubectl -n storage exec garage-storage-0-0 -c garage -- /garage layout show
   ```

   Garage then copies about half of the eu-west-1 data back to the new node. You do not have to stop S3 for this.
