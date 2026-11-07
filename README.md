# Syg

**Syg is a typed language for the part of Kubernetes configuration that goes
wrong: how a service's objects refer to each other.** You declare a service
once; Syg derives its Deployment, Service, disruption budget, autoscaler,
routes, identity and network policy, and checks them as one graph before
anything reaches a cluster.

```syg
module shop

service api {
  image "registry.example.com/shop-api:1.4.2"
  replicas 3
  port http 8080
  resources { cpu 250m, memory 256Mi }
  health {
    live GET :http /livez
    ready GET :http /readyz
  }
  disruption { maxUnavailable 1, evictUnhealthy true }
  internal :http
}
```

That is a Deployment, a Service and a PodDisruptionBudget, with every selector,
label and port reference derived from the one declaration, and it checks
clean.

## What it gives you

**Mistakes you cannot write.** A Service whose selector matches no pod, a route
to a port that does not exist, a RoleBinding to a Role that is not there, an
autoscaler aimed at the wrong Deployment: Syg has no field in which to write
them. Selectors, references and bindings are derived from names, and a name
that does not resolve is an error at the line you wrote.

**Checks of decisions that fail together.** In a study of 48 real
configurations, two relationship mistakes were common:

- **`single-replica-budget`**: a disruption budget on a single replica. With
  `minAvailable 1` it blocks every node drain and cluster upgrade until someone
  forces it; with `maxUnavailable 1` it protects nothing.
- **`shared-probe-endpoint`**: liveness and readiness on the same endpoint. If
  the endpoint checks a dependency, an outage of the dependency fails every
  pod's liveness probe at once, and the kubelet restarts every replica.

Every finding names the line, says what will happen in production, and how to
fix it. Change `replicas 3` to `replicas 1` above:

```console
$ syg check shop
…
warning[single-replica-budget]: disruption budget on api, which runs a single replica
  --> shop/shop.syg:12:3
     |
  12 |   disruption { maxUnavailable 1, evictUnhealthy true }
     |   ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
  --> shop/shop.syg:5:3
    |
  5 |   replicas 1
    |   ^^^^^^^^^^ one replica here
   = consequence: with one replica there is no non-disruptive eviction: `minAvailable 1` blocks every drain of the node it lands on, and `maxUnavailable 1` permits the eviction the budget was written to prevent, so the budget either stops all maintenance or does nothing
   = help: run more than one replica if this workload needs to survive node maintenance; if a single replica is correct, remove the budget and accept the restart
   = explain: syg explain single-replica-budget  (CHK-PDB-005)

1 warning, 3 notes
```

**It fits what you have.** `syg build` writes plain manifests, a Kustomize
base with overlays, or Argo CD Applications. Syg never applies anything: your
pipeline does, as it does today. Custom resources (cert-manager, Istio, the
Prometheus Operator, ...) are written as YAML inside a module and checked
through declared relations.

## Install

```console
$ brew install vishisht16/tap/syg                       # macOS, Linux
$ curl -fsSL https://syg.vishisht.tech/install.sh | sh  # macOS, Linux
> scoop bucket add syg https://github.com/vishisht16/syg; scoop install syg   # Windows
```

In GitHub Actions, `uses: vishisht16/setup-syg@v1`; in other CI, the install
script, or the image `ghcr.io/vishisht16/syg` where a step runs an image's own
command. Every archive and package is checksummed, signed and attested, and
every archive and the image come with an SBOM:
[security](https://syg.vishisht.tech/security.html) says how to verify them,
and [install](https://syg.vishisht.tech/install.html) covers `.deb` and `.rpm`
packages, shell completions and downloading by hand.

## Learn it

- [Quickstart](https://syg.vishisht.tech/quickstart.html): a service from
  `syg init` to a cluster.
- [What Syg catches](https://syg.vishisht.tech/rules/): every check, by what
  goes wrong.
- [Language](https://syg.vishisht.tech/language.html) and
  [CLI](https://syg.vishisht.tech/cli.html) reference.
- [Migrating](https://syg.vishisht.tech/migrate-helm.html) from Helm,
  Kustomize or plain YAML.

The same documentation is in [`docs/`](docs/README.md), and `syg explain NAME`
explains any finding offline.

## What Syg will not do

Syg does not deploy, enforce at admission, provision infrastructure or manage
secret values, and it is not a general configuration language. The
[non-goals](https://syg.vishisht.tech/non-goals.html) list each, with the
failure each refusal prevents.

## Licence, privacy, security

Syg is distributed under the [Syg EULA](EULA.md). The code in this
repository that builds, publishes and installs it is under the MIT licence
([LICENSE](LICENSE)). Syg sends anonymous usage statistics, with no names,
paths or code; [PRIVACY.md](PRIVACY.md) says exactly what, and
`SYG_TELEMETRY=off` turns them off. To report a vulnerability, see
[SECURITY.md](SECURITY.md); for anything else, [SUPPORT.md](SUPPORT.md).

The source is not public. This repository holds the releases, the installers
and the [relay](relay/) that receives the usage statistics. Every release here
is built and tested by this repository's own
[release workflow](.github/workflows/release.yml), and every commit to the
source is tested by its [CI](.github/workflows/ci.yml), on Linux, macOS and
Windows and on Kubernetes clusters.

Syg is made by Vishisht Mishra
([github.com/Vishisht16](https://github.com/Vishisht16)).

Kubernetes is a registered trademark of The Linux Foundation. Syg is not
affiliated with or endorsed by it.
