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

This step handles stop points 2 and 3. Make these changes in `kubernetes/apps/storage/garage/cluster/garagecluster.yaml`:

```yaml
  layoutManagement:
    autoApply: true
    minNodesHealthy: 2
    drain:
      unverifiedPeersPolicy: AssumeConsistent

  replication:
    consistencyMode: consistent
```

Commit and push the change. Flux then restarts the Garage pods one at a time. While the restarted node is down, writes stop for a short time.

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

### 10. Remove the peer policy

Remove `drain.unverifiedPeersPolicy: AssumeConsistent` from `garagecluster.yaml`, then commit and push. The default policy is `Block`. With `Block`, a future automatic drain stops and waits for you. Keep `consistencyMode: consistent`.

## After the recovery

Garage moves data to the new node after the layout change. The resync queues on the storage nodes are high for some time and then go down. You do not have to do anything for this.

The new node can appear at its pod IP in `garage status` for some time. This does not affect the recovery.
