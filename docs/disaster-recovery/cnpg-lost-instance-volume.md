# CNPG: rebuild instances that lost their volume

This procedure rebuilds CNPG (CloudNativePG) instances whose `miroir-local` volume is gone. A dead disk on a node causes this. Each cluster has 2 instances, and the healthy instance on another node keeps a full copy of the data.

The procedure was first used on 2026-12-16, after the Kingston disk on talos-01 died. Eight standby instances on talos-01 were rebuilt in about 5 minutes. The largest one had a 100Gi volume.

## Terms

- Instance: one Postgres pod of a CNPG cluster, with its own PVC of the same name.
- Primary: the instance that accepts writes. The `PRIMARY` column of `kubectl get cluster` shows it.
- Standby: an instance that copies the primary through streaming replication.
- Lost instance: an instance whose volume was on the dead disk.

## Symptoms

- `kubectl get cluster.postgresql.cnpg.io -A` shows `READY 1` of `INSTANCES 2`, with the status `Waiting for the instances to become active`.
- The lost instances stay in `Init:0/2`, and all of them are on the node with the dead disk.
- The pod events show this message from the miroir CSI driver:

  ```
  MountVolume.MountDevice failed for volume "pvc-..." : rpc error: code = DataLoss desc = volume pvc-... was formatted before but /dev/vg-miroir-local/pvc-... reads blank — refusing to reformat
  ```

The new `miroir-local` pool has an empty logical volume under the old PVC name. The driver does not format a volume that held data before, so the pod waits forever. The data on that volume is gone, and the procedure does not try to get it back.

## Before you start

1. List the lost instances. Every pod that is not ready and is on the node with the dead disk is one:

   ```sh
   kubectl get pods -A -l cnpg.io/cluster -o wide | grep -v Completed
   ```

2. Make sure that each lost instance shows the `reads blank` message. If a pod shows a different error, do not use this procedure for that pod.

   ```sh
   kubectl -n <namespace> get events --field-selector involvedObject.name=<instance>,reason=FailedMount
   ```

3. Make sure that the primary of each affected cluster runs on a different node and is ready. The `PRIMARY` column must name an instance that is not lost:

   ```sh
   kubectl get cluster.postgresql.cnpg.io -A
   ```

   If the primary was on the dead disk, CNPG promotes the standby to primary after the failover delay. Wait until the `PRIMARY` column names the healthy instance. If CNPG did not promote a standby, stop here. Deleting the PVC of the only remaining copy destroys the data.

4. Make sure that WAL archiving works on each primary. This step does not block the rebuild, but a failing archive needs a fix of its own (see "Related problems"):

   ```sh
   kubectl get cluster.postgresql.cnpg.io -A -o json | jq -r '.items[] | "\(.metadata.namespace)/\(.metadata.name) \((.status.conditions[]? | select(.type=="ContinuousArchiving") | .status))"'
   ```

## Procedure

For each lost instance, delete the PVC and then the pod. The PVC delete uses `--wait=false`, because the PVC stays until its pod is gone.

```sh
kubectl -n <namespace> delete pvc <instance> --wait=false
kubectl -n <namespace> delete pod <instance>
```

CNPG then creates a new PVC and a new pod with the same name. It copies the data from the primary with `pg_basebackup`. The scheduler can put the new instance on any node that has room. The new instance does not have to go back to the node with the dead disk.

Do not delete the PVC or the pod of a primary.

## Make sure that the recovery worked

1. All clusters show `Cluster in healthy state`, with `READY` equal to `INSTANCES`:

   ```sh
   kubectl get cluster.postgresql.cnpg.io -A
   ```

2. The primary shows the new standby in streaming state. Run this command on the primary:

   ```sh
   kubectl -n <namespace> exec <primary> -c postgres -- psql -tAc "select application_name, state, replay_lag from pg_stat_replication"
   ```

A large volume takes longer to copy. During the copy, the new pod is in `Init` with the `join` init container running.

## Before a planned node rebuild

If you plan to wipe the volumes of a node, move every primary off that node first. The standbys on that node are then the only instances that lose their volume, and you rebuild them with the procedure above.

1. Make sure that S3 traffic to Garage works. Do not switch over a primary while S3 is stopped. A switchover needs the old primary to archive its last WAL file.
2. List the primaries on the node:

   ```sh
   kubectl get cluster.postgresql.cnpg.io -A -o json \
     | jq -r '.items[] | "\(.metadata.namespace) \(.metadata.name) \(.status.currentPrimary)"' \
     | while read ns c p; do echo "$ns/$c $p $(kubectl -n $ns get pod $p -o jsonpath='{.spec.nodeName}')"; done
   ```

3. Switch over one cluster at a time. The `kubectl cnpg promote` plugin is not installed here. The plugin only sets the target primary on the Cluster status, so set it with a status patch:

   ```sh
   kubectl -n <namespace> patch cluster.postgresql.cnpg.io <cluster> --subresource=status --type=merge \
     -p '{"status":{"targetPrimary":"<standby>","phase":"Switchover in progress","phaseReason":"Switching over to <standby>"}}'
   ```

4. Wait until the cluster shows `Cluster in healthy state` with the new primary, and the old primary streams as a standby. Then do the next cluster. On 2026-12-17 each switchover took about 10 seconds.

Do not cordon the node to move the primaries. A cordon also makes the descheduler evict other pods, for example the Garage pod. The graceful Talos reset cordons and drains the node itself, and that is safe after the primaries are gone.

After the rebuild, each standby took 15 seconds to 2 minutes, including the two 100Gi rreading-glasses volumes.

## If both instances are lost

If the dead disk held both instances of a cluster, no copy is left in Kubernetes. When the cnpg component creates a cluster, the cluster restores from its backup in Garage (`kubernetes/components/cnpg`). Delete the Cluster object and its PVCs. Flux then creates the cluster again, and it restores from the last base backup and the archived WAL. Data written after the last archived WAL file is lost.

## Related problems

### WAL archiving fails because the bucket is full

The barman sidecar log shows this message:

```
An error occurred (AccessDenied) when calling the PutObject operation: Forbidden: Bucket size quota is reached
```

To find the message, run:

```sh
kubectl -n <namespace> logs <primary> -c plugin-barman-cloud --since=10m | grep -i quota
```

While archiving fails, the primary keeps all WAL files in `pg_wal` on its own volume. If that volume fills up, Postgres stops. Look at the free space:

```sh
kubectl -n <namespace> exec <primary> -c postgres -- df -h /var/lib/postgresql/data
```

To fix the problem, increase `DATABASE_BUCKET_SIZE` on the `<app>-database` Kustomization, then commit and push. The new quota must hold the current bucket size plus the WAL that waits in `pg_wal`.

The cleanup deletes a base backup and its older WAL only after a newer base backup is outside the retention window. With a weekly backup schedule, a short retention window does not free space. If you want a short window, keep the daily default schedule.

On 2026-12-16, the `rreading-glasses-gr-postgres` bucket was full because a large metadata update wrote about 127 GiB of WAL in two days.
