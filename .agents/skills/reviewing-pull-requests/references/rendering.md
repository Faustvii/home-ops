# Rendering a HelmRelease with flate

When a chart version or a HelmRelease's values change, render the
HelmRelease with this repository's values, from the repository root, with
the namespace as a filter:

```
flate build hr <name> -n <namespace> --no-progress
```

A `--path` below the repository root fails with "no HelmRelease named":
each app's Kustomization reads an ExternalArtifact from the
ArtifactGenerator in `kubernetes/apps/flux-system`, and flate finds it
only from the whole tree.

With git history, diff the whole branch against the base, which flate
renders from that revision's Git objects:

```
flate diff all --base origin/main --skip-kinds=Secret --no-progress -o diff
```

flate skips Secrets and CRDs by default. `--skip-kinds=Secret` skips only
Secrets, so the diff shows the CRD changes of a chart update. Do not
narrow the diff with `-n`: it can print nothing and exit 0 for a real
change.

Do not use `flate diff hr` here: in v0.8.1 it misses rendered HelmRelease
changes on this layout, with a name and with `-n`.

kritika's checkout has no git history, so only the head renders there.
To check a CRD schema there, build with
`--only-kinds=CustomResourceDefinition`, or read it upstream at the new tag
when that output is too large to keep.

A named render selects the HelmRelease and the inputs it needs. flate
does not render the other HelmReleases in the namespace, and the exit
status covers only that selection. Only a failure the change caused is a
finding on the changed line: a value the chart's schema rejects, a
template that errors on this repository's values. A failed input the
change does not touch, or a source flate failed to fetch, says nothing
about the change.

A render that succeeds is an offline approximation of what the cluster
applies: Secrets are left out, patches Flux applies from a parent
Kustomization are missing, and templates that branch on Kubernetes
capabilities see flate's bundled version, not the cluster's. Within that,
take the label values, resource names and ports the search for
dependents needs from the render rather than from a reading of the template.
When the whole output is too long, narrow a build with `--only-kinds <kind>`
or filter the rendered YAML. Where only the head renders, what the base
produced is read upstream, or from the names this repository already
refers to.
