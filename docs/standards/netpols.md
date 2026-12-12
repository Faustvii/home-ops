# Network Policies

## Naming Convention

All network policies have a name that follows this format:

```
np-<type>-<action>-<description>
```

| Field | Description | Allowed values |
| --- | --- | --- |
| `type` | The direction of traffic that the policy governs. | `e` for egress, `i` for ingress, `x` for both |
| `action` | The action of the policy. | `a` for allow, `d` for deny |
| `description` | A short name in lowercase with hyphens. | See the rules that follow |

Use `a` for a policy that contains only allow rules. If the policy isolates a pod but contains only allow rules, also use `a`. Use `d` only for a policy that contains deny rules.

Write the description as follows:

- Egress policy: `to-<target>`. The target is the destination of the traffic.
- Ingress policy for one service: the name of the protected service.
- Generic ingress policy: `from-<source>`. The source is the origin of the traffic.
- Policy that restricts a pod: the name of the restriction.

Examples:

- `np-e-a-to-vpn-proxy-http`: egress (`e`) policy that allows (`a`) traffic to the HTTP port of `vpn-proxy`.
- `np-i-a-vpn-proxy`: ingress (`i`) policy that allows (`a`) traffic to `vpn-proxy`.
- `np-e-a-dns-only`: egress (`e`) policy that allows (`a`) only DNS and blocks all other traffic.
- `np-i-a-from-host`: ingress (`i`) policy that allows (`a`) traffic from the local node.

## Application

A policy applies to a pod in one of three ways:

- Explicit purpose: the policy names the pods in its own selector.
- Apply-by-default: the policy selects all pods. Only the default-deny baseline and deny policies use this way.
- Apply-by-label: the policy selects pods that carry a label of the form `<direction>.netpol.home.arpa/<name>: allow`.

See [the label reference](labels.md) for the supported labels.

### Apply-by-label rules

- The value of the label is always `allow`. A policy cannot select a deny rule with a label.
- Put the label on the pod template. A label on a HelmRelease or a Deployment does not select its pods. Also label the pods of jobs and hooks.
- A shared allowance must be staged. A staged policy sets `enableDefaultDeny` to `false` for its direction. It adds permissions and blocks nothing.
- A policy that restricts a pod is isolating. It does not set `enableDefaultDeny`. An example is `dns-only`.
- The ingress policy of a service is staged. The baseline isolates the pod. The exception is `vpn-proxy`, because its ingress policy is isolating.
- Policies add their permissions together. A broad label grants more access than a service usually needs. Use specific peers and ports for internal connections.
- In the ingress policy of a service, add the expression `io.kubernetes.pod.namespace` with the operator `Exists` to each client rule. Without it, Cilium limits the clients to the namespace of the policy.

### VPN pods

A pod with a second network interface for the VPN (Multus `net1`) must have the label `egress.netpol.home.arpa/dns-only`. Cilium governs only the primary interface. The label keeps all Internet traffic of the pod on the VPN.

A pod with `dns-only` must not have a label that permits Internet traffic: `internet`, `internet-https`, `world` or `world-https`. Such a label opens the primary interface and the VPN lock does not work.

## Default-deny baseline

The baseline isolates pods. An isolated pod can send and receive only the traffic that a policy allows. The baseline has these policies:

| Policy | Selects | Effect |
| --- | --- | --- |
| `np-x-a-default-deny` | All pods | Isolates the pods in both directions. Its empty rules allow nothing. |
| `np-x-a-kube-system` | All pods in `kube-system` | Allows all traffic in both directions. Staged. |
| `np-x-a-cilium-health` | The `cilium-health` endpoint of each node | Allows traffic to and from `host` and `remote-node`. The Cilium agents probe this endpoint from the other nodes. Staged. |
| `np-e-a-kubedns` | All pods, except kritika runners | Allows DNS to CoreDNS on TCP and UDP 53. Also allows ICMP "destination unreachable" to the kube-dns service address `10.43.0.10`. Staged. |
| `np-i-a-kubedns` | CoreDNS | Allows DNS on TCP and UDP 53 from all pods, and from `host` and `remote-node`. Staged. |

A pod outside `kube-system` gets DNS. It gets other traffic only through its labels and the policies of its services. A pod without labels gets only DNS.

The pods in `kube-system` need no labels. A wrong rule in this namespace can stop the whole cluster. A compromised component in this namespace can also change the policies.

The kritika runners do not get DNS from `np-e-a-kubedns`. The kritika chart gives them a DNS policy that allows only some names. A rule without a name filter allows all names.

When the kernel gets a late DNS answer on a closed socket, it sends "port unreachable" to the kube-dns service address. Cilium does not map this reply to the CoreDNS pod. The ICMP rule in `np-e-a-kubedns` allows this reply.

A deny rule wins over all allow rules. For example, `np-e-d-nfs` blocks TCP and UDP 2049 for all pods except `blackbox-exporter-nfs`. A deny policy can select all pods.

Before you deploy a new app, add the labels that its pods need. Include the pods of jobs, hooks and movers. Without labels, the pods get only DNS. If a connection fails, look for dropped traffic in Hubble and add the missing label. Do not use the global `policyAuditMode`, because it also stops `dns-only` and `np-e-d-nfs`.

## Policy placement

Put a policy that needs no knowledge of one service in `kubernetes/apps/kube-system/cilium/netpols/egress/` or `ingress/`. The files `default-deny.yaml` and `kube-system-allow-all.yaml` are at the top of the `netpols` directory. One Flux Kustomization applies the whole `netpols` directory. Each subdirectory has a `kustomization.yaml` that lists its files, because Kustomize does not support wildcards.

Put a policy for one service beside the manifests of that service. This includes the labelled client allowances for the service. Add the policy to the Kustomization of the service. The service owns the deployment and the removal of its policies.
