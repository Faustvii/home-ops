# Labels

Labels select network policies for pods. This document gives the format of the labels and lists them. See [the network policy standard](netpols.md) for the rules of use.

Labels that this repository defines have this format:

```
<direction>.netpol.home.arpa/<name>
```

The direction is `egress` or `ingress`. The name is the capability, the service, or the restriction. For a service with more than one protocol, add the protocol: `<service>-<protocol>`.

One label does not have a direction. `netpol.home.arpa/observability` identifies a collector, for example vmagent. A collector is a pod that scrapes metrics from other pods.

Examples of valid labels:

- `egress.netpol.home.arpa/dns-only`
- `egress.netpol.home.arpa/internet-https`
- `ingress.netpol.home.arpa/vpn-proxy`

When you create a new label, add it to the table that follows.

A service can have a pair of labels: `egress.netpol.home.arpa/<service>` on its clients and `ingress.netpol.home.arpa/<service>` on its pods. The policies are beside the manifests of the service. These services have labels: `autobrr`, `bookarr`, `byparr`, `calibre`, `calibre-web`, `envoy-external`, `envoy-internal`, `flaresolverr`, `freshrss`, `llmkube-inference`, `mailpit`, `modelrouter`, `otlp`, `plex`, `plexanilistsync`, `prowlarr`, `qbittorrent`, `qbooks`, `qwen3-embedding`, `radarr`, `readarr`, `rreading-glasses`, `sonarr`, `sonarr-anime`, `speedtest-tracker`, `vlsingle`, `vmalertmanager`, `vmsingle`, `vpn-proxy`, `vtsingle`, `wyoming-piper`, `wyoming-whisper` and `znc`.

Some services have only one label of the pair:

- `otlp` and `speedtest-tracker` have only the client label.
- `modelrouter`, `vlsingle`, `vmalertmanager`, `vmsingle` and `vtsingle` have only the client label. The ingress policy of the service selects its pods by their app labels. The `modelrouter` ingress policy also names each client pod. If you add a client, add it to `np-i-a-modelrouter` in `kubernetes/apps/ai/modelrouter/app/networkpolicy.yaml`.
- `wyoming-piper` and `wyoming-whisper` have only the server label, because their only client is Home Assistant outside the cluster.

The `envoy-external` and `envoy-internal` policies are in `kubernetes/apps/network/envoy-gateway/app/ciliumnetworkpolicy.yaml`, not in the generic directory. The table that follows lists them, because many apps use them.

The `otlp` label allows traffic to `otel-collector` in `observability` on TCP 4317 and 4318. The `rreading-glasses` label allows traffic to both `rreading-glasses-gr` and `rreading-glasses-hc`. The `llmkube-inference` label allows traffic on TCP 8080 to all llmkube model pods in `ai`. The `qwen3-embedding` label allows traffic only to the embedding model.

The `postgres` label allows traffic to the instances of all CNPG clusters on TCP 5432. The `components/cnpg` component adds the ingress policy for each cluster. That policy also allows replication, the operator and the backups to Garage. The `inheritedMetadata` of the Cluster gives the pods the `apiserver`, `host` and `observability` labels.

## Label Reference

The policies for the generic labels are staged. A staged policy adds permissions and blocks nothing. See [the network policy standard](netpols.md#apply-by-label-rules).

The `internet` labels exclude three private ranges: `10.0.0.0/8`, `172.16.0.0/12` and `192.168.0.0/16`. These ranges include the pod network, the LAN and the VLANs.

| Label | Description | Relevant to | Allowed values |
| --- | --- | --- | --- |
| `egress.netpol.home.arpa/apiserver` | Allow outgoing traffic to the Kubernetes API server on TCP 6443. | Pods that use the Kubernetes API | `allow` |
| `egress.netpol.home.arpa/cluster` | Allow outgoing traffic to all pods and nodes of the cluster. | All pods | `allow` |
| `egress.netpol.home.arpa/dns-only` | Isolate the pod. Allow only DNS to CoreDNS on TCP and UDP 53. | Pods with a VPN interface | `allow` |
| `egress.netpol.home.arpa/dragonfly` | Allow outgoing traffic to the shared Dragonfly in `database` on TCP 6379. | Clients of Dragonfly | `allow` |
| `egress.netpol.home.arpa/garage` | Allow outgoing traffic to the Garage S3 API in `storage` on TCP 3900. | Pods that use a Garage bucket directly | `allow` |
| `egress.netpol.home.arpa/envoy-external` | Allow outgoing traffic to the `envoy-external` gateway on TCP 10080 and 10443 and UDP 10443. This includes traffic to its LoadBalancer address. | Pods that call a hostname of `envoy-external` | `allow` |
| `egress.netpol.home.arpa/envoy-internal` | Allow outgoing traffic to the `envoy-internal` gateway on TCP 10080 and 10443 and UDP 10443. This includes traffic to its LoadBalancer address. | Pods that call a hostname of `envoy-internal` | `allow` |
| `egress.netpol.home.arpa/host` | Allow outgoing traffic to the local node. | All pods | `allow` |
| `egress.netpol.home.arpa/internet` | Allow outgoing IPv4 traffic to addresses outside the private ranges. | All pods | `allow` |
| `egress.netpol.home.arpa/internet-https` | Allow outgoing traffic on TCP and UDP 443 to addresses outside the private ranges. | All pods | `allow` |
| `egress.netpol.home.arpa/postgres` | Allow outgoing traffic to the instances of all CNPG clusters on TCP 5432. | Clients of a CNPG cluster | `allow` |
| `egress.netpol.home.arpa/talos-api` | Allow outgoing traffic to the Talos API of the nodes on TCP 50000, and to the Kubernetes API VIP on TCP 6443. `talosctl upgrade` uses the VIP to drain a node. | Pods that call the Talos API, for example tuppr | `allow` |
| `egress.netpol.home.arpa/vpn-proxy-http` | Allow outgoing traffic to `vpn-proxy` on TCP 8888. | Clients of `vpn-proxy` | `allow` |
| `egress.netpol.home.arpa/vpn-proxy-socks` | Allow outgoing traffic to `vpn-proxy` on TCP 1080. | Clients of `vpn-proxy` | `allow` |
| `egress.netpol.home.arpa/world` | Allow outgoing traffic to all addresses outside the cluster. This includes the private ranges. | All pods | `allow` |
| `egress.netpol.home.arpa/world-https` | Allow outgoing traffic on TCP and UDP 443 to all addresses outside the cluster. | All pods | `allow` |
| `ingress.netpol.home.arpa/apiserver` | Allow incoming traffic from the Kubernetes API server. | Pods that serve webhooks or API extensions | `allow` |
| `ingress.netpol.home.arpa/cluster` | Allow incoming traffic from all pods and nodes of the cluster. | All pods | `allow` |
| `ingress.netpol.home.arpa/envoy-external` | Allow incoming traffic from the `envoy-external` gateway. | Pods behind `envoy-external` | `allow` |
| `ingress.netpol.home.arpa/envoy-internal` | Allow incoming traffic from the `envoy-internal` gateway. | Pods behind `envoy-internal` | `allow` |
| `ingress.netpol.home.arpa/host` | Allow incoming traffic from the local node. This includes the kubelet probes. | All pods | `allow` |
| `ingress.netpol.home.arpa/internet` | Allow incoming IPv4 traffic from addresses outside the private ranges. | All pods | `allow` |
| `ingress.netpol.home.arpa/observability` | Allow incoming traffic from collectors on all ports. | Pods that collectors scrape | `allow` |
| `ingress.netpol.home.arpa/vpn-proxy` | Allow incoming traffic from pods that carry a client label of `vpn-proxy`. Block all other incoming traffic. | The `vpn-proxy` pod | `allow` |
| `ingress.netpol.home.arpa/world` | Allow incoming traffic from all addresses outside the cluster. This includes the private ranges. | All pods | `allow` |
| `netpol.home.arpa/observability` | Allow outgoing traffic to pods with `ingress.netpol.home.arpa/observability`. | Collectors | `"true"` |

Apply the labels to pod templates. A label on a HelmRelease or a Deployment does not select its pods.

Policies do not apply to pods with `hostNetwork: true`, for example node-exporter. These pods use the address of the node, so `ingress.netpol.home.arpa/observability` does not select them. A collector needs `egress.netpol.home.arpa/cluster` to reach them.
