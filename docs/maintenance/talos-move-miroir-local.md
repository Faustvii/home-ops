# Talos: move miroir-local to the system disk

This procedure moves the `miroir-local` LVM pool of a node to its system disk and caps EPHEMERAL at 512GB. EPHEMERAL is the Talos partition for etcd, container images, kubelet data, and logs. The procedure wipes every `miroir-local` volume on the node.

It was used on 2026-12-17 for talos-02, where `miroir-local` moved from the Crucial P310 to the Samsung system disk. talos-01 got the same layout on 2026-12-16 after its Kingston disk failed.

The node was back after about 4 minutes. The whole procedure, with the Garage drain, took about 40 minutes.

## How Talos finds the volume

Talos finds an existing `miroir-local` partition by its partition label alone:

```yaml
locator:
  match: volume.partition_label == "r-miroir-local"
```

The disk selector in the RawVolumeConfig is used only to create a new partition. If the old partition is still on the old disk, Talos finds it on boot and keeps using it. So the reset must wipe the old disk. A partition wipe after the boot is too late. Talos also refuses to wipe a partition that miroir uses.

To see the locator of a node, run:

```sh
talosctl -n <node> get volumeconfigs r-miroir-local -o yaml
```

## Before you start

- Make sure that etcd has three healthy members. The node leaves etcd during the reset, and etcd then runs on two members.
- Make sure that the other `miroir-local` nodes have room for the Garage data of this node.

## Procedure

1. In `talos/node/<node>/04-volumes.yaml`, change the `miroir-local` RawVolumeConfig to the serial of the system disk, with `minSize: 1TB`. Add a VolumeConfig for EPHEMERAL with `provisioning.maxSize: 512GB`. See `talos/node/talos-01/04-volumes.yaml`.
2. Drain the Garage storage node on this node. Do steps 1 to 7 of "Move a healthy storage node" in `docs/disaster-recovery/garage-lost-node-identity.md`. Do not delete the GarageNode yet.
3. Move every CNPG primary off the node. See "Before a planned node rebuild" in `docs/disaster-recovery/cnpg-lost-instance-volume.md`.
4. Apply the configuration without a reboot. If topf runs without a terminal, it needs `--confirm=false`. Run this command from `talos/`:

   ```sh
   topf apply --mode no-reboot --nodes-filter <node> --confirm=false
   ```

   Nothing changes on disk yet. `talosctl -n <node> get volumestatus` still shows the old partitions.

5. Make sure that the old disk has the expected device name:

   ```sh
   talosctl -n <node> get disks
   ```

6. Reset the node. Use the device name of the old disk from step 5. The reset wipes the whole old disk, including all partitions on it.

   ```sh
   talosctl -n <node> reset --graceful --reboot \
     --system-labels-to-wipe EPHEMERAL \
     --user-disks-to-wipe /dev/<old-disk>
   ```

   With `--graceful`, Talos cordons and drains the node and removes it from etcd. After the reboot, the node joins etcd again with a new member ID.

7. Make sure that the node has the new layout:

   ```sh
   talosctl -n <node> get volumestatus
   talosctl -n talos-01 etcd members
   ```

   EPHEMERAL must be 512 GB. `r-miroir-local` must be a new partition on the system disk. etcd must have three members.

8. Rebuild the CNPG standbys on the node, as in the procedure of `docs/disaster-recovery/cnpg-lost-instance-volume.md`. miroir makes new, empty volumes for the old PVs, and refuses to mount them with `reads blank`.
9. Replace the Garage storage node. Do steps 3 and 4 of "Rebuild the disks under a storage node" in `docs/disaster-recovery/garage-lost-node-identity.md`.
10. When the Garage rebalance is done, make sure that Garage is healthy:

    ```sh
    kubectl -n storage exec garage-storage-0-0 -c garage -- /garage json-api GetClusterHealth
    ```

After the reboot, the node pulls all its container images again. This can take some time, and the pods on the node start late.
