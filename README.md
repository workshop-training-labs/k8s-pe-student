# Kubernetes Platform Engineering · lab guides and files

Everything you need for the hands-on labs. It is already on your lab VM in `~/lab/course`.

> **Day 1, first 15 minutes: [START-HERE.md](START-HERE.md)** (connect to your lab VM, activate your Red Hat Developer Sandbox for Module 4).

> **Keep handy all week: [CHEATSHEET.md](CHEATSHEET.md)** ([PDF](CHEATSHEET.pdf)): connecting, the `lab` command, contexts, port rules and quick fixes.
>
> **New word? [GLOSSARY.md](GLOSSARY.md)** ([PDF](GLOSSARY.pdf)): every course term, module by module, with an A-Z index.

> **Want more depth? [reference/](reference/)**: the instructor's notes workbook (Docker, Kubernetes, Helm, CNI/CSI and more), optional reading.

## Lab guides

| Day | Module | Guide | Slides (PDF) |
|---|---|---|---|
| 1 | M1 · Lab platform and Kubernetes architecture | [m1/README.md](m1/README.md) | [m01-slides.pdf](slides/m01-slides.pdf) |
| 1 | M2 · Images, Pods, Deployments, Services and configuration | [m2/README.md](m2/README.md) | [m02-slides.pdf](slides/m02-slides.pdf) |
| 1 | M3 · Probes, requests and limits, QoS, namespaces and quotas | [m3/README.md](m3/README.md) | [m03-slides.pdf](slides/m03-slides.pdf) |
| 1 | M4 · Distributions: OKE, OCNE and OpenShift basics | [m4/README.md](m4/README.md) | [m04-slides.pdf](slides/m04-slides.pdf) |
| 2 | M5 · Pod lifecycle, rollouts, disruption budgets and labels | [m5/README.md](m5/README.md) | [m05-slides.pdf](slides/m05-slides.pdf) |
| 2 | M6 · Scheduling: affinity, topology spread, taints, DaemonSets and static Pods | [m6/README.md](m6/README.md) | [m06-slides.pdf](slides/m06-slides.pdf) |
| 2 | M7 · Helm basics, the metrics pipeline and the Horizontal Pod Autoscaler | [m7/README.md](m7/README.md) | [m07-slides.pdf](slides/m07-slides.pdf) |
| 2 | M8 · Event-driven autoscaling with KEDA | [m8/README.md](m8/README.md) | [m08-slides.pdf](slides/m08-slides.pdf) |
| 3 | M9 · Services deep dive and north-south traffic with Gateway API | [m9/README.md](m9/README.md) | [m09-slides.pdf](slides/m09-slides.pdf) |
| 3 | M10 · Istio: architecture, traffic management, resilience and mTLS | [m10/README.md](m10/README.md) | [m10-slides.pdf](slides/m10-slides.pdf) |
| 3 | M11 · Storage: volumes, claims, StorageClasses and StatefulSets | [m11/README.md](m11/README.md) | [m11-slides.pdf](slides/m11-slides.pdf) |
| 4 | M12 · RBAC, ServiceAccounts and NetworkPolicy | [m12/README.md](m12/README.md) | [m12-slides.pdf](slides/m12-slides.pdf) |
| 4 | M13 · TLS with cert-manager, secrets with External Secrets | [m13/README.md](m13/README.md) | [m13-slides.pdf](slides/m13-slides.pdf) |
| 4 | M14 · Identity: OpenLDAP, Keycloak and OIDC | [m14/README.md](m14/README.md) | [m14-slides.pdf](slides/m14-slides.pdf) |
| 4 | M15 · API gateway: APISIX, with TLS and tokens | [m15/README.md](m15/README.md) | [m15-slides.pdf](slides/m15-slides.pdf) |
| 4 | M16 · Upgrades and patching | [m16/README.md](m16/README.md) | [m16-slides.pdf](slides/m16-slides.pdf) |
| 5 | M17 · Logging: from `kubectl logs` to a log pipeline | [m17/README.md](m17/README.md) | [m17-slides.pdf](slides/m17-slides.pdf) |
| 5 | M18 · Helm chart authoring | [m18/README.md](m18/README.md) | [m18-slides.pdf](slides/m18-slides.pdf) |
| 5 | M19 · GitOps with Argo CD | [m19/README.md](m19/README.md) | [m19-slides.pdf](slides/m19-slides.pdf) |
| 5 | M20 · Capstone: how the tools fit together | [m20/README.md](m20/README.md) | [m20-slides.pdf](slides/m20-slides.pdf) |

More modules are added here as the course goes on. Each module ends with a clean-up step and starts from a small baseline: a running cluster, Metrics Server and the `localhost/web` image. If you fall behind, `lab start mN` brings you to the start of module N.

## Your lab VM in one minute

```
lab help      list the lab commands
lab status    your cluster, kubectl context and course version
lab cluster   delete and recreate your kind cluster (after a VM restart, or when it's broken)
lab update    refresh ~/lab/course, only when the instructor announces a fix
lab start m3  catch up to the start of a module, only if you're behind
```

| Folder | What it is |
|---|---|
| `~/lab/course/` | this repository, read-only: guides, YAML, the demo app |
| `~/lab/work/` | your own copies: copy a module folder here before you edit |
| `~/lab/cluster.yaml` | what `lab cluster` builds: 1 control plane + 3 workers |

**Reading a guide on the VM:** open it in VS Code and press `Ctrl+Shift+V` for the formatted view, or open this repository on GitHub in Chrome. Commands copy exactly from either.

## What's in this repository

| Folder | Used in | What's in it |
|---|---|---|
| `m1/` | M1 | The lab guide |
| `m2/` | M2 | The lab guide, plus Pod, multi-container Pod, Redis, ConfigMap, Secret example and web Deployment + Services |
| `m2/oke/` | M2 | The web Deployment for the shared OKE cluster (image from OCIR) |
| `m3/` | M3 | The lab guide, the web tier with each probe added in turn, QoS/memory/CPU demo Pods, the team-a quota and the break-fix; `setup.sh` (catch-up) |
| `m4/` | M4 | The lab guide (kind vs OKE, OKE from the OCI side, OCNE, OpenShift on the Developer Sandbox) and the "it works on kind" break-fix |
| `m5/` | M5 | The lab guide, the web tier with rollout settings, polite/deaf shutdown Pods, a crash loop, the PDB; `setup.sh` (catch-up) |
| `m6/` | M6 | The lab guide, affinity and spread Deployments, a dedicated-node workload, a DaemonSet agent, a static Pod, priority classes |
| `m7/` | M7 | The lab guide, the web tier sized for autoscaling, the HPA; `setup.sh` (catch-up) |
| `m8/` | M8 | The lab guide, a Redis queue and worker, the queue and cron ScaledObjects |
| `m9/` | M9 | The lab guide, web v1 and v2 with four Services, a NodePort, the Envoy Gateway setup and routes, the OKE NLB manifest; `setup.sh` (catch-up) |
| `m10/` | M10 | The lab guide, the mesh app (web v1 and v2, a client), subsets and routes, the timeout, mTLS and authorization policies; `setup.sh` (catch-up) |
| `m11/` | M11 | The lab guide, a claim and a writer Pod, a PostgreSQL StatefulSet, the break-fix claim |
| `m12/` | M12 | The lab guide, the deployer ServiceAccount and Role, a Pod that reads the API, the shop app and its NetworkPolicies |
| `m13/` | M13 | The lab guide, the lab CA issuers, the HTTPS proxy, the External Secrets objects for kind and for OCI Vault |
| `m14/` | M14 | The lab guide, Helm values for OpenLDAP and Keycloak, the directory's people and groups, and a small OIDC sign-in app |
| `m15/` | M15 | The lab guide, Helm values for APISIX and Keycloak, the shop's Ingress, API-key, TLS and token routes |
| `m16/` | M16 | The lab guide, a v1.35 cluster definition, an app with a PodDisruptionBudget, manifests with removed APIs |
| `m17/` | M17 | The lab guide, three web replicas, a log sink, Fluent Bit values and a JSON-logging Pod |
| `m18/` | M18 | The lab guide and the finished shop chart (`solution/shop/`) |
| `m19/` | M19 | The lab guide, Gitea, Argo CD values, the shop Application and an AppProject |
| `m20/` | M20 | The lab guide, the shop Application (automated) and its front door (certificate, TLS, token route) |
| `slides/` | All | The slide decks as PDFs, one per module (slides only); see [slides/README.md](slides/README.md) |
| `lib/` | M3 onwards | `catchup.sh`: shared functions for the `mN/setup.sh` catch-up scripts |
| `app/web/` | M2 onwards | The demo web tier (FastAPI + Redis) and its `Containerfile`; M3 adds the teaching hooks (`STARTUP_DELAY`, `/chaos/*`) |
