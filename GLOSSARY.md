# Glossary · Kubernetes Platform Engineering

The terms of this course, module by module, in the order each module introduces them. Each term is defined **once**, in the module where you first meet it; later modules list it under "Also used here". The last column names the nearest trap.

- Looking up one word: use the [A-Z index](#index) at the end.
- Preparing for a module: read its section before the lab (links: `GLOSSARY.md#m1` … `GLOSSARY.md#m20`).
- Commands, contexts, ports and quick fixes: [CHEATSHEET.md](CHEATSHEET.md).

Versions as on your lab VM (`~/lab/VERSIONS.txt`): Kubernetes 1.36, kind 0.33, Podman 5.8, Helm 4.3, Istio 1.30, Argo CD 3.6, KEDA 2.21, Envoy Gateway 1.10, cert-manager 1.21.

---

## Day 1

<a id="m1"></a>
### M1 · Lab platform and Kubernetes architecture

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| Lab VM / golden image | Your own Oracle Linux 9 VM in OCI (2 OCPU, 32 GB), used as `student` without sudo. Every lab VM starts from the same golden image: tools, pinned versions, pre-pulled images and kernel settings for rootless kind. | `ssh -i ~/.ssh/k8s-pe-student … student@<VM_PUBLIC_IP>` | A container image: the golden image is a whole VM disk |
| SSH tunnel to localhost:13389 | `-L 13389:127.0.0.1:3389` forwards a port on your laptop to the VM's Remote Desktop server, which listens only on the VM's loopback. | Remote Desktop client to `localhost:13389` | Opening port 3389 on the internet: it is never opened |
| Rootless Podman | Podman running as `student` without root, using user namespaces. The course's only container engine. | `podman ps` | Docker: not used in this course (licensing); rootless Podman can't bind ports below 1024 |
| kind | "Kubernetes in Docker", here driven by Podman: each Kubernetes node is a container on your VM. | `kind create cluster --config <file>` | Minikube or a VM-based cluster: kind nodes share your VM's kernel |
| The `lab` command | The course helper on your VM: `lab status`, `lab cluster`, `lab start mN`, `lab images mN`, `lab update`. | `lab status` | A wrapper for the exercises: you still type every `kubectl` command yourself |
| kubectl context / `kind-lab` | A named (cluster, user, namespace) entry in your kubeconfig; your prompt shows `(context:namespace)`. `kind-lab` is your own kind cluster, where you are cluster-admin. | `kubectl config use-context kind-lab` | The `oke` context (M2), where you only own `studentNN` |
| NodePort host ports ≥ 30000 | kind maps VM ports 30080, 30443, 30090 and 30091 into the cluster's NodePorts. Rootless Podman can't use ports below 1024. | `localhost:30080` | The container port (8080) the app itself listens on |
| Control plane | The components that store and act on cluster state: API server, etcd, scheduler, controller-manager. On kind they run as static Pods on `lab-control-plane`. | `kubectl get pods -A -o wide` | Worker nodes, which run your Pods |
| Node | A machine that runs Pods; here a kind container. Each worker carries a zone label. | `kubectl get nodes -o wide -L topology.kubernetes.io/zone` | A Pod: one node runs many Pods |
| API server (kube-apiserver) | The only component that talks to etcd. Every client, including the kubelet and controllers, reads and writes through its REST API. | `kubectl get --raw='/readyz?verbose'` | etcd, which is only the store behind it |
| etcd | The consistent key-value store that holds every object in the cluster. | `etcdctl` (inside the etcd Pod) | A database you query directly in normal work: you go through the API server |
| Scheduler (kube-scheduler) | Picks a node for each Pod that has none. It writes `spec.nodeName`; it starts nothing. | Exercise 9.1 "No scheduler": the Pod stays `Pending` | The kubelet, which actually starts the containers |
| Controller-manager | Runs the control loops (Deployment, ReplicaSet, Node, EndpointSlice …) that drive actual state toward declared state. | Exercise 9.2 "No controller-manager" | The scheduler: no controller-manager means no new Pods at all |
| kubelet | The node agent (a systemd unit, not a Pod) that starts containers through the container runtime and reports status. | `systemctl is-active kubelet containerd` (inside a node) | kube-proxy, which handles Service traffic |
| kube-proxy | A DaemonSet that turns Services into iptables rules on every node. | `iptables-save` | A proxy process in the data path: with iptables mode no process forwards packets |
| CoreDNS | The cluster DNS (a Deployment in `kube-system`) that answers `<service>.<namespace>.svc.cluster.local`. | `nslookup` from a Pod | `/etc/hosts` on the VM |
| Static Pod / mirror Pod | A Pod the kubelet starts from a file in `/etc/kubernetes/manifests`, without the scheduler; the control plane runs this way on kind. The API shows a read-only mirror Pod, so deleting it there changes nothing lasting. | `/etc/kubernetes/manifests` | A DaemonSet, which the API server and a controller manage |
| DaemonSet | Runs one Pod on every (matching) node, e.g. kube-proxy, kindnet, log agents. | `kubectl get pods,ds,deploy -n kube-system` | A Deployment, which runs N replicas wherever the scheduler puts them |
| Reconciliation loop | Controllers compare declared state (spec) with observed state (status) and act until they match, again and again. | Exercise 8.4 "Self-healing" | A one-off script: the loop keeps running |
| Owner reference | The `metadata.ownerReferences` link from a Pod to its ReplicaSet to its Deployment; deleting the owner garbage-collects the children. | Exercise 8.3 "The ownership chain" | Labels: owners are explicit links, labels are only selectors |
| Pod CIDR | The address range each node hands out to its Pods (one per node); every Pod gets its own IP. | `kubectl get nodes -o custom-columns=NODE:.metadata.name,POD_CIDR:.spec.podCIDR` | The Service range (10.96.0.0/16), which holds virtual IPs |
| Service / ClusterIP | A stable virtual IP and DNS name in front of a set of Pods selected by label. | `kubectl get svc` | A Pod IP, which changes when the Pod is replaced |
| EndpointSlice | The list of ready Pod IPs and ports behind a Service, kept by a controller. | `kubectl get endpointslices` | The old `Endpoints` object it replaces |
| Helm | The package manager for Kubernetes (Helm 4). M1 uses it to install Metrics Server from a local chart. | `helm upgrade --install metrics-server` | kubectl apply: Helm also keeps a release history (M7) |
| Metrics Server | Collects CPU and memory from every kubelet and serves them through the `metrics.k8s.io` API. | `kubectl top nodes` | Prometheus: Metrics Server keeps only the latest values, no history |

<a id="m2"></a>
### M2 · Images, Pods, Deployments, Services and configuration

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| Containerfile | The build recipe for an image (Podman's name for a Dockerfile; same syntax). | `cat Containerfile` | The image it produces |
| Image layer | Each build step adds a read-only filesystem layer; layers are shared and cached between images. | `podman image inspect` | A volume, which is writable and outlives the container |
| OCI image | The open image format (Open Container Initiative) that Podman builds and every registry stores. | `podman build` | OCI, Oracle Cloud Infrastructure: same three letters, unrelated |
| Pod | The smallest unit Kubernetes schedules: one or more containers sharing one network namespace (one IP) and volumes. | `kubectl get pod` | A container: a Pod can hold several |
| Init container | A container that runs to completion before the app containers start. | `Init:0/2` in the STATUS column | A sidecar, which keeps running |
| Native sidecar | An init container with `restartPolicy: Always`: it starts first and runs beside the app for the Pod's whole life. | `restartPolicy: Always` | An ordinary second container, which has no start order |
| emptyDir | A scratch volume that lives as long as the Pod; containers in the Pod share it. | `emptyDir` in `02-pod-multi.yaml` | A PersistentVolume (M11), which outlives the Pod |
| Deployment | Declares N identical Pods and a rollout strategy; it manages ReplicaSets, which manage Pods. | `kubectl create deployment` | A ReplicaSet, which a Deployment creates for you |
| ReplicaSet | Keeps a fixed number of Pods matching a label selector; one per Deployment revision. | `kubectl get rs` | A Deployment: you never edit ReplicaSets directly |
| Rollout / rollback | A Deployment changes Pods by creating a new ReplicaSet and scaling the old one down; rollback scales the previous one back up. | `kubectl rollout undo` | Recreating the Deployment |
| targetPort | The container port a Service forwards to; `port` is what clients use. | `targetPort` | `port` and `nodePort` |
| Service types | `ClusterIP` (inside the cluster), `NodePort` (plus a port on every node), `LoadBalancer` (plus an external load balancer from the cloud). | `kubectl get svc` (TYPE column) | Ingress or Gateway (M9, M15), which route HTTP |
| Secret | An object for sensitive values; stored base64-encoded, not encrypted (unless the cluster encrypts etcd). | `kubectl get secret … -o jsonpath` and `base64 -d` | Encryption: base64 is encoding |
| ConfigMap | Non-secret configuration, consumed as environment variables or as files. | Exercise 7.2 "Change the ConfigMap and watch" | A Secret; and env vars, which only change when the Pod restarts |
| Immutable ConfigMap | `immutable: true`: the data can't be changed, only replaced; the kubelet stops watching it. | `kubectl create configmap frozen` | A read-only mount, which still updates |
| OCI API signing key | An RSA key pair whose public half you upload to your OCI user; the OCI CLI signs requests with the private half. | `oci setup keys` | An auth token (for the registry) |
| Compartment | An OCI folder for resources and policies; your seat has one (`train-userNN`). | `--compartment-id` | A Kubernetes namespace |
| OKE | Oracle Container Engine for Kubernetes: the managed Kubernetes on OCI. The class shares one cluster, `k8s-pe-oke`. | `oci ce cluster create-kubeconfig` | kind, which runs on your VM |
| `oke` context | Your context for the shared OKE cluster; default namespace `studentNN`. | `--context oke` | `kind-lab` |
| Seat number (`$NN`) | Your two-digit seat (`01`…), set once in M1; names your namespace `student$NN` and your OCI user. | `echo $NN` | The VM's IP address |
| OCIR | OCI Container Registry, at `hyd.ocir.io` in Hyderabad. | `$REG/$NS/student$NN/web:1.0` | Docker Hub |
| Tenancy namespace | The short random string that identifies your tenancy in OCIR paths (also called the Object Storage namespace). | `oci os ns get` | A Kubernetes namespace |
| Auth token | A password-like token for your OCI user, used for `podman login` to OCIR. Shown once. | `podman login "$REG"` | The API signing key (for the CLI) |
| imagePullSecret | A `kubernetes.io/dockerconfigjson` Secret the kubelet uses to pull from a private registry. | `ocir-pull` | A Secret mounted into the app |
| ImagePullBackOff | The Pod can't pull its image (wrong path or tag, or no pull secret); the kubelet retries with growing delays. | `ImagePullBackOff` | CrashLoopBackOff (M5), where the image runs and then exits |

<a id="m3"></a>
### M3 · Probes, requests and limits, QoS, namespaces and quotas

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| Namespace | A scope for names, RBAC, quotas and defaults inside one cluster. | `kubectl create namespace` | Isolation: namespaces are not network walls (3.4) |
| Ready vs Running | `Running`: the containers started. `READY 1/1`: readiness passed, so the Pod is in its Service's EndpointSlice. | the READY column | Each other: Running is not ready (1.2) |
| Readiness probe | "May I get traffic?" Failing removes the Pod from Service endpoints; nothing restarts. | `readinessProbe` | Liveness, which restarts |
| Liveness probe | "Should I be restarted?" Failing makes the kubelet kill and restart the container. | `livenessProbe` | Readiness |
| Startup probe | Holds off liveness and readiness until a slow start has finished. | `startupProbe` | A longer `initialDelaySeconds`, which delays every restart too |
| Allocatable | Node capacity minus what is reserved for the system and kubelet: what the scheduler can hand out. | `kubectl describe node` (Allocatable) | Capacity, the raw size |
| Resource request | What the scheduler reserves for a container; the Pod fits on a node only if the requests fit. | `requests:` | Actual use, which can be higher or lower |
| Resource limit | The ceiling at run time: memory over the limit is killed, CPU over the limit is throttled. | `limits:` | A request |
| QoS class | `Guaranteed` (requests = limits), `Burstable`, `BestEffort` (none set); decides who is evicted first under node pressure. | `qosClass` | Priority (M6), which affects scheduling and preemption |
| OOMKilled | The kernel killed the container for going over its memory limit; exit code 137. | `Last State: Terminated, Reason: OOMKilled` | Eviction, where the kubelet removes a whole Pod |
| CPU throttling | A container at its CPU limit is slowed down, not killed. | `cpu.stat` (`nr_throttled`) | OOMKilled |
| Pending | The Pod has no node yet: no node fits its requests, selectors or taints. The scheduler's event says why. | `0/4 nodes are available` | ContainerCreating, where a node is already chosen |
| ResourceQuota | A cap per namespace on total requests, limits and object counts. | `describe resourcequota` | LimitRange, which works per container |
| LimitRange | Default and maximum requests and limits per container in a namespace; fills in what a Pod leaves out. | `kubectl describe limitrange` | ResourceQuota |
| `exceeded quota` | The API server rejects a create that would go over a ResourceQuota; for Deployments the error appears on the ReplicaSet's events. | `exceeded quota` | Pending: a quota rejection creates no Pod at all |

<a id="m4"></a>
### M4 · Distributions: OKE, OCNE and OpenShift basics

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| Distribution | Upstream Kubernetes plus a vendor's choices: installer, OS, network plugin, storage, add-ons, support and upgrades. | Exercise 1 "One API, two clusters" | A fork: the API is the same |
| Managed control plane | On OKE, Oracle runs the API server and etcd; you don't see them as Pods. | Exercise 1.4 "Can you see the control plane?" | kind, where the control plane is a container you can inspect |
| Node pool | A group of OKE worker nodes with one shape, image and Kubernetes version; scaled and upgraded together. | Exercise 1.2 "Where does a node come from?" | An instance pool (the course's lab VMs) |
| Enhanced cluster | The OKE cluster type with add-ons, workload identity (M13) and more; the course cluster is one. | `ENHANCED_CLUSTER` | Basic cluster, which lacks those features |
| Flannel / VCN-native pod networking | Two OKE network options: flannel gives Pods an overlay network; VCN-native gives each Pod an IP from the VCN. The course cluster uses flannel. | `FLANNEL_OVERLAY` | kindnet, kind's own plugin |
| Cluster add-on | A component OKE installs and updates for you (CoreDNS, kube-proxy, CertManager, Metrics Server, Istio …). | `oci ce cluster list-addons` | Something you install with Helm yourself |
| Cloud controller manager | The OKE component that links nodes to their OCI VMs (`providerID` is the node's OCID), adds shape, fault-domain and zone labels, and creates load balancers. | `providerID` | The controller-manager (M1), which runs Kubernetes' own loops |
| StorageClass | Names a provisioner and its parameters; a claim that names it gets a volume created on demand. | `kubectl --context oke get storageclass` | A PersistentVolume, which is the volume itself |
| OCNE | Oracle Cloud Native Environment: Oracle's Kubernetes for your own servers or VMs (reading only). | Exercise 3 "Where OCNE fits" | OKE, which is the managed service |
| OpenShift | Red Hat's Kubernetes distribution with builds, Routes, Projects and stricter security defaults. | Developer Sandbox | OKD (the community build) |
| Developer Sandbox | A free, time-limited OpenShift account with one or two Projects. | `oc login --server="$SERVER"` | A full cluster: you are a user, not an admin |
| `oc` | The OpenShift CLI: all of kubectl plus OpenShift commands. | `oc whoami` | kubectl, which also works there |
| Project | OpenShift's namespace with a default network policy, quota and role bindings attached. | `oc project` | A plain namespace |
| BuildConfig / ImageStream | Build an image inside the cluster from Git or a local directory, and track its tags in an ImageStream. | `oc new-build` / `oc start-build` | `podman build` on your VM |
| Route | OpenShift's HTTP(S) ingress object, older than Ingress and Gateway API. | `oc create route edge web --service web` | An Ingress |
| SCC (`restricted-v2`) | Security Context Constraints: OpenShift runs containers with a random non-root UID by default. | `restricted-v2` | Pod Security admission in upstream Kubernetes |

Also used here: Node (M1), Allocatable (M3), OKE (M2), compartment (M2).

## Day 2

<a id="m5"></a>
### M5 · Pod lifecycle, rollouts, disruption budgets and labels

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| Label | A key=value pair on any object, used to select and group. | `kubectl get pods --show-labels` | An annotation, which can't be selected on |
| Label selector | A query over labels (`app=web,tier!=cache`) that Services, ReplicaSets and `kubectl -l` use. | `kubectl get pods -l` | A field selector (`--field-selector`) |
| Orphan Pod | A Pod whose labels no longer match its ReplicaSet: the ReplicaSet makes a replacement and leaves the orphan running for debugging. | Exercise 1.3 "Take a Pod out of its ReplicaSet" | Deleting the Pod |
| Pod phase | `Pending`, `Running`, `Succeeded`, `Failed`, `Unknown`: a coarse summary of the Pod. | `.status.phase` | Conditions and container states, which give the detail |
| Pod conditions | `PodScheduled`, `Initialized`, `ContainersReady`, `Ready`: each true or false with a reason. | `{range .status.conditions[*]}{.type}={.status}` | The phase |
| SIGTERM and grace period | On delete, the kubelet sends SIGTERM, waits `terminationGracePeriodSeconds` (default 30 s), then SIGKILL. | `terminationGracePeriodSeconds` | An instant kill |
| preStop hook | A command or HTTP call that runs before SIGTERM, e.g. to drain connections. | `preStop` | A liveness probe |
| CrashLoopBackOff | A container keeps exiting; the kubelet restarts it with a growing delay (up to 5 minutes). On 1.36 STATUS often shows the last exit (`Error`) while it waits. | RESTARTS column and the `BackOff` event | ImagePullBackOff (M2) |
| Rolling update | A Deployment replaces Pods a few at a time; `maxSurge` and `maxUnavailable` set the pace. | `maxSurge` / `maxUnavailable` | Recreate |
| minReadySeconds | How long a new Pod must stay ready before it counts as available. | `minReadySeconds` | A readiness probe's `initialDelaySeconds` |
| Rollout pause / resume | Batches several spec changes into one rollout. | `kubectl rollout pause` | Scaling to zero |
| progressDeadlineSeconds | How long a rollout may make no progress before the Deployment reports `ProgressDeadlineExceeded`. It does not roll back. | `ProgressDeadlineExceeded` | An automatic rollback (Kubernetes has none) |
| Recreate strategy | Delete all old Pods, then start the new ones: downtime, but never two versions at once. | Exercise 3.5 "Recreate, for comparison" | RollingUpdate |
| Cordon / drain | Cordon marks a node unschedulable; drain also evicts its Pods, respecting PDBs. | `kubectl drain` | Deleting the node |
| Eviction | A Pod removed through the Eviction API, which checks PodDisruptionBudgets first. | `Cannot evict pod as it would violate the pod's disruption budget` | Deleting a Pod, which ignores PDBs |
| PodDisruptionBudget (PDB) | The minimum available (or maximum unavailable) Pods during voluntary disruptions such as drains. | `kubectl get pdb` | Protection against crashes or node failures (involuntary) |

Also used here: Deployment and ReplicaSet (M2), readiness probe (M3).

<a id="m6"></a>
### M6 · Scheduling: affinity, topology spread, taints, DaemonSets and static Pods

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| nodeSelector | The simplest placement rule: run only on nodes with these labels. | `nodeSelector` | Node affinity, which can express more |
| Node affinity | Placement rules on node labels: `required…` (a filter) or `preferred…` (a score). | `requiredDuringSchedulingIgnoredDuringExecution` | Pod affinity |
| IgnoredDuringExecution | Affinity is checked only at scheduling time; a label change later doesn't move running Pods. | Exercise 1.3 "IgnoredDuringExecution" | NoExecute taints, which do evict |
| Pod affinity / anti-affinity | Place a Pod near (or away from) Pods with certain labels, per `topologyKey`. | `didn't match pod anti-affinity rules` | Node affinity |
| topologyKey | The node label that defines "the same place": `kubernetes.io/hostname` (node) or `topology.kubernetes.io/zone` (zone). | `topologyKey` | A label on the Pod |
| Topology spread constraint | Keep Pods evenly spread across nodes or zones, within `maxSkew`. | `topologySpreadConstraints` | Anti-affinity, which allows at most one per domain |
| maxSkew / whenUnsatisfiable | The allowed difference between the fullest and emptiest domain; `DoNotSchedule` leaves a Pod Pending, `ScheduleAnyway` only prefers. | `didn't match pod topology spread constraints` | A replica count |
| Taint | A node property that repels Pods: `key=value:NoSchedule`, `PreferNoSchedule` or `NoExecute`. | `kubectl taint node` | A label, which attracts only through selectors |
| Toleration | Lets a Pod run on a tainted node. It doesn't send the Pod there: combine with affinity. | `tolerations:` | Node affinity |
| NoExecute | A taint effect that also evicts running Pods without a matching toleration (`tolerationSeconds` delays it). | `NoExecute` | NoSchedule, which leaves running Pods alone |
| Untolerated taint | The scheduler message for a node excluded by a taint; on 1.36 it doesn't name the key. | `had untolerated taint(s)` | A missing label |
| DaemonSet rolling update | DaemonSets update one node at a time (`maxUnavailable: 1` by default). | `kubectl rollout status ds` | A Deployment rollout |
| PriorityClass | Gives Pods a priority number; higher-priority Pods are scheduled first. | `lab-high` | QoS class (M3) |
| Preemption | To place a high-priority Pod, the scheduler evicts lower-priority Pods from a node. | `Preempted by pod` | Eviction under node pressure |

Also used here: DaemonSet and static Pod (M1), Pending (M3), cordon (M5).

<a id="m7"></a>
### M7 · Helm basics, the metrics pipeline and the Horizontal Pod Autoscaler

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| Chart | A package of templated Kubernetes manifests plus default values. | `helm show values` | A release |
| Values | The inputs that fill a chart's templates: defaults in `values.yaml`, yours from `-f` or `--set`. | `helm get values` | Environment variables |
| Release | One installed instance of a chart in a namespace, with a name and a revision history. | `helm list` | A chart: one chart can have many releases |
| Revision | Each install, upgrade or rollback adds a numbered revision, stored as a Secret in the release's namespace. | `helm history` | A Deployment revision |
| Release Secret | Where Helm keeps the release state: `sh.helm.release.v1.<name>.v<N>`. | `owner=helm` | Your app's Secrets |
| `helm template` | Renders the manifests locally without installing anything. | `helm template` | `--dry-run`, which also contacts the cluster |
| `helm rollback` | Makes a new revision with an earlier revision's manifests. | `helm rollback` | `kubectl rollout undo` |
| Metrics pipeline | kubelet (cAdvisor) → Metrics Server → `metrics.k8s.io` API → `kubectl top` and the HPA. | `kubectl get --raw /apis/metrics.k8s.io/v1beta1/nodes` | Prometheus, a separate monitoring system |
| `kubectl top` | Shows current CPU and memory from the Metrics API; values are seconds old. | `kubectl top pods` | `kubectl describe node` (requests and limits, not use) |
| HorizontalPodAutoscaler (HPA) | Changes a workload's replica count so a metric (here CPU vs request) stays near its target. | `kubectl get hpa` | VPA, which changes requests; and the cluster autoscaler, which adds nodes |
| Target utilization | The HPA's goal as a percentage of the CPU **request**, not of the limit or the node. | `averageUtilization` | The CPU limit |
| Scale-down stabilization | The HPA waits (default 300 s) before scaling down, to avoid flapping. | Exercise 4.3 "Watch it scale down" | The cooldown in KEDA (M8) |

Also used here: Helm and Metrics Server (M1), resource request (M3).

<a id="m8"></a>
### M8 · Event-driven autoscaling with KEDA

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| KEDA | Kubernetes Event-driven Autoscaling: scales workloads on external events (queues, schedules …), down to zero. | `helm install keda` | The HPA, which KEDA creates and feeds |
| Operator | A controller with its own custom resources that manages an application (KEDA, cert-manager, ESO are operators). | `keda-operator` | A human operator |
| Custom resource (CRD) | A new API type added to the cluster; the CRD defines its schema. | `kubectl get crd \| grep keda.sh` | A ConfigMap holding configuration |
| ScaledObject | KEDA's resource that links a Deployment to triggers; KEDA creates and manages an HPA for it. | `ScaledObject` | ScaledJob |
| Trigger / scaler | One event source and its threshold, e.g. a Redis list and `listLength`. | `listLength` | The HPA's CPU target |
| Scale to zero | KEDA scales to 0 replicas when there is no work and back to 1 on the first event (activation). The HPA alone can't go below 1. | `0/0` in the READY column | Deleting the Deployment |
| pollingInterval | How often KEDA checks the trigger (default 30 s). | `pollingInterval` | The HPA's own sync period |
| cooldownPeriod | How long after the last activity KEDA waits before scaling to zero (default 300 s). | `cooldownPeriod` | The HPA's scale-down stabilization |
| External metrics API | `external.metrics.k8s.io`, served by KEDA's metrics server, where the HPA reads event-based metrics. | `keda-operator-metrics-apiserver` | `metrics.k8s.io` (Metrics Server) |
| Cron scaler | A trigger that sets a replica count for a time window. | `cron` | A CronJob, which runs Pods on a schedule |
| ScaledJob | Starts one Job per event instead of scaling a Deployment. | `ScaledJob` | ScaledObject |
| TriggerAuthentication | Holds credentials a scaler needs, by reference to a Secret. | `TriggerAuthentication` | A Secret mounted into the app |

Also used here: HPA (M7), Deployment (M2).

## Day 3

<a id="m9"></a>
### M9 · Services deep dive and north-south traffic with Gateway API

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| iptables mode | kube-proxy writes NAT rules (`KUBE-SERVICES`, `KUBE-SVC-…`, `KUBE-SEP-…`) that pick a backend per connection at random. | `iptables-save` | A load balancer process |
| Headless Service | `clusterIP: None`: no virtual IP; DNS returns every ready Pod IP and the client picks. | `web-headless` | A ClusterIP Service |
| trafficDistribution | A Service field that asks kube-proxy to prefer endpoints in the client's own zone (`PreferSameZone`). | `PreferSameZone` | Topology spread (M6), which places Pods |
| NodePort | A Service type that opens one port (30000–32767) on every node. | `nodePort` | Host ports on your VM, which kind maps to NodePorts |
| externalTrafficPolicy | `Cluster` (any node forwards, source IP is lost) or `Local` (only nodes with a Pod answer, the client IP is kept). | `externalTrafficPolicy` | trafficDistribution |
| North-south vs east-west | Traffic into the cluster from outside vs traffic between services inside it. | Exercise 3 | Ingress vs egress |
| Gateway API | The successor to Ingress: role-oriented resources (GatewayClass, Gateway, HTTPRoute) with weights, headers and more. | `kubectl get gatewayclass` | Ingress (M15), the older single resource |
| Envoy Gateway | The Gateway API implementation used here (1.10); it runs Envoy proxies configured from your routes. | `gateway-helm` | Istio's gateway (not used) |
| GatewayClass | Which controller implements Gateways (cluster-scoped; the platform team's part). | `GatewayClass` | A StorageClass, which follows the same pattern for storage |
| Gateway | A listener (port, protocol, hostnames) that a controller provisions as a running proxy. | `kubectl get gateway` | A gateway Pod |
| HTTPRoute | The app team's rules: match paths or hosts and send to `backendRefs` with weights. | `backendRefs` | A VirtualService (M10) |
| Canary split | Sending a small weighted share of traffic to a new version. | `weight` | A rolling update (M5), which replaces Pods |
| OCI Network Load Balancer | A layer-4 OCI load balancer that OKE creates for a `LoadBalancer` Service with the NLB annotation. | `load-balancer-type` in `oke/web-nlb.yaml` | The flexible (layer-7) OCI Load Balancer |

Also used here: Service, EndpointSlice, kube-proxy, CoreDNS (M1), readiness (M3), zone label (M1).

<a id="m10"></a>
### M10 · Istio: architecture, traffic management, resilience and mTLS

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| Service mesh | A layer of proxies beside every workload that adds routing, retries, mTLS and telemetry without app changes. | Exercise 2 "Join the mesh" | An API gateway (M15), which sits only at the edge |
| istiod | Istio's control plane: turns Istio and Kubernetes resources into Envoy configuration and issues workload certificates. | `istio-system` | The proxies (the data plane) |
| Envoy sidecar | The `istio-proxy` container injected into each Pod; all traffic in and out passes through it. | `-c istio-proxy` | The app container |
| Sidecar injection | A mutating webhook adds the sidecar to new Pods in namespaces labelled `istio-injection=enabled`. | `istio-injection` | Native sidecars (M2), which you write yourself |
| xDS | The APIs (CDS, LDS, EDS, RDS) istiod uses to push configuration to every Envoy. | `istioctl proxy-status` | Kubernetes watches |
| `istioctl proxy-config` | Shows what one Envoy was told: clusters, endpoints, routes, listeners. | `istioctl proxy-config` | `kubectl describe` |
| VirtualService | Istio routing rules: match requests and split them by weight across subsets, add timeouts, retries and faults. | `VirtualService` | An HTTPRoute (M9) |
| DestinationRule | Defines subsets (by label, e.g. `version: v2`) and policies for traffic to a host. | `DestinationRule` | A VirtualService, which routes to those subsets |
| Subset | A named group of a service's Pods selected by label. | `subset` | A ReplicaSet |
| Timeout | The longest the proxy waits for an upstream before it returns `504`. | `timeout` | A readiness probe timeout |
| Fault injection | The proxy adds delays or returns errors on purpose to test resilience. | `fault` | A real outage |
| Retries | The proxy repeats failed requests (`attempts`, `perTryTimeout`, `retryOn`). | `retries` | App-level retries, which multiply with these |
| mTLS | Mutual TLS: both sides present certificates; Istio issues and rotates them automatically. | `PeerAuthentication` | One-way TLS (M13), where only the server proves who it is |
| PeerAuthentication (`STRICT` / `PERMISSIVE`) | Whether a workload accepts plain text: `PERMISSIVE` accepts both, `STRICT` only mTLS. | `STRICT` | AuthorizationPolicy |
| SPIFFE identity | The workload's mTLS name, `spiffe://cluster.local/ns/<ns>/sa/<serviceaccount>`. | `spiffe` | A DNS name |
| AuthorizationPolicy | Allow or deny requests by caller identity, namespace, path or method. | `AuthorizationPolicy` | NetworkPolicy (M12), which works on IPs and ports |

Also used here: Envoy (M9), canary split (M9), Deployment labels (M5).

<a id="m11"></a>
### M11 · Storage: volumes, claims, StorageClasses and StatefulSets

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| PersistentVolume (PV) | A piece of storage in the cluster, created by a provisioner or by an admin. | `kubectl get pv` | The claim |
| PersistentVolumeClaim (PVC) | A namespaced request for storage (size, access mode, class); it binds to one PV. | `kubectl get pvc` | A PV |
| Dynamic provisioning | The StorageClass's provisioner creates a PV when a claim needs one. | `local-path` | A static PV made by hand |
| WaitForFirstConsumer | The claim stays `Pending` until a Pod uses it, so the volume is created on that Pod's node. | `WaitForFirstConsumer` | `Immediate` binding |
| Bound | The claim and a PV are paired one-to-one. | `Bound` | Mounted: binding happens before any Pod mounts it |
| Access mode | `ReadWriteOnce` (one node), `ReadWriteMany` (many nodes), `ReadOnlyMany`, `ReadWriteOncePod`. | `ReadWriteOnce` | A file permission |
| Local volume pinning | A local-path PV has node affinity: a Pod using it can only run on that node. | `nodeAffinity` | A network volume, which can follow the Pod |
| Reclaim policy | What happens to the PV when its claim is deleted: `Delete` (default for dynamic) or `Retain` (kept, `Released`). | `Retain` | A backup |
| StatefulSet | Pods with stable names (`db-0`, `db-1`), stable DNS through a headless Service, and one claim each. | `volumeClaimTemplates` | A Deployment, whose Pods are interchangeable |
| volumeClaimTemplates | A StatefulSet creates one PVC per replica from this template; the PVC survives scale-down. | `volumeClaimTemplates` | A shared claim |
| Ordered start | StatefulSet Pods start one at a time, in order, each after the previous one is ready (default `OrderedReady`). | Exercise 4.1 "Create it" | A Deployment's parallel start |
| OCI Block Volume | The network disk OKE's CSI driver attaches for a claim; it can move to another node in the same AD. | `Block Volume` | local-path on kind |

Also used here: StorageClass (M4), headless Service (M9), emptyDir (M2).

## Day 4

<a id="m12"></a>
### M12 · RBAC, ServiceAccounts and NetworkPolicy

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| Authentication vs authorization | Who you are (certificate, token, OIDC) vs what you may do (RBAC). | `kubectl auth whoami` | Each other |
| `kubectl auth can-i` | Asks the API server whether a user may do a verb on a resource. | `kubectl auth can-i` | Trying it and reading the error |
| Impersonation (`--as`) | Run a request as another user or ServiceAccount (needs the `impersonate` permission). | `--as=$SA` | Logging in as that user |
| ServiceAccount | An identity for processes in Pods, namespaced: `system:serviceaccount:<ns>:<name>`. | `ServiceAccount` | A human user, which Kubernetes doesn't store |
| Role / RoleBinding | A set of permissions in one namespace, and the binding that grants it to a user, group or ServiceAccount. | `kubectl create role` | ClusterRole / ClusterRoleBinding |
| ClusterRole / ClusterRoleBinding | Cluster-wide permission sets. A ClusterRole bound with a RoleBinding applies in one namespace only. | `kubectl get clusterrole` | Cluster-wide access, which only a ClusterRoleBinding gives |
| Aggregated ClusterRole | `admin`, `edit` and `view` collect rules from ClusterRoles with an aggregation label, e.g. for CRDs. | `aggregate-to-` | A role you edit by hand |
| Bound ServiceAccount token | A short-lived, audience-bound token from the TokenRequest API. | `kubectl create token` | The old long-lived token Secrets |
| Projected token volume | How a Pod gets its ServiceAccount token: a file that the kubelet refreshes. | `projected` | A Secret volume |
| automountServiceAccountToken | Set to `false` to give a Pod no API token at all. | `automountServiceAccountToken` | Deleting the ServiceAccount |
| Client certificate user | A user whose name and groups come from the CN and O fields of a certificate the cluster CA signed. | `CertificateSigningRequest` | A ServiceAccount |
| NetworkPolicy | Allow-lists for Pod traffic by Pod labels, namespaces, IP ranges and ports; enforced by the network plugin (kindnet here). | `describe networkpolicy` | Istio AuthorizationPolicy (M10) |
| Default deny | An empty `podSelector` with no allow rules: every Pod in the namespace is isolated until you allow traffic. | `default-deny` | Deleting Services |

Also used here: namespace (M3), DaemonSet (M1), Secret (M2).

<a id="m13"></a>
### M13 · TLS with cert-manager, secrets with External Secrets

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| cert-manager | An operator that requests, stores and renews TLS certificates as Kubernetes resources. | `helm install cert-manager` | A certificate authority itself |
| Issuer / ClusterIssuer | Where certificates come from (self-signed, a CA, ACME); namespaced or cluster-wide. | `01-issuers.yaml` | A Certificate |
| Lab CA | A self-signed root (`isCA: true`) whose key then signs the lab's certificates. | `selfSigned` | A public CA such as Let's Encrypt |
| Certificate | Declares the certificate you want (DNS names, duration); cert-manager writes the key and certificate into a TLS Secret. | `kubectl get certificate` | The TLS Secret it fills |
| TLS Secret | A `kubernetes.io/tls` Secret with `tls.crt` and `tls.key`. | `tls.crt` | An Opaque Secret |
| renewBefore | How long before expiry cert-manager renews; renewal makes a new certificate in the same Secret. | `renewBefore` | `duration` |
| External Secrets Operator (ESO) | Copies secrets from an external manager (OCI Vault, …) into Kubernetes Secrets and keeps them in sync. | `helm install external-secrets` | Sealed Secrets, which encrypt Secrets into Git |
| SecretStore / ClusterSecretStore | How ESO reaches a provider, with which credentials; namespaced or cluster-wide. | `SecretStore` | The Secret itself |
| ExternalSecret | Names the remote keys to fetch and the target Kubernetes Secret to write. | `ExternalSecret` | A Secret |
| refreshInterval | How often ESO re-reads the source; a rotation at the source reaches the Secret within this time. | `refreshInterval` | Pods seeing the change: env vars still need a restart (M2) |
| OCI Vault | OCI's managed key and secret store (vault, master key, secret). | `oci vault secret create-base64` | A Kubernetes Secret |
| Workload identity | OKE lets a ServiceAccount call OCI APIs as itself, allowed by an IAM policy that names the namespace and ServiceAccount, with no API key in the cluster. | `eso-reader` | An API signing key stored in a Secret |

Also used here: Secret (M2), operator and CRD (M8), compartment (M2), enhanced cluster (M4).

<a id="m14"></a>
### M14 · Identity: OpenLDAP, Keycloak and OIDC

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| LDAP / OpenLDAP | A directory protocol and an open-source server holding users and groups as entries in a tree. | `ldapsearch` | A database with tables |
| DN (distinguished name) | An entry's full path in the tree, e.g. `uid=alice,ou=people,dc=shop,dc=lab`. | `uid=` | A username alone |
| Keycloak | An identity provider: logins, users, groups, and OIDC and SAML tokens for applications. | `kcadm.sh` | LDAP, which only stores identities |
| Realm | An isolated Keycloak space with its own users, clients and settings. | `realm` | A Kubernetes namespace |
| Client | An application registered in a realm, with a client ID, allowed redirects and flows. | `client_id` | A user |
| User federation | Keycloak reads users and groups from LDAP instead of storing them itself. | User Federation | Importing users once |
| OIDC (OpenID Connect) | An identity layer on OAuth 2.0: the provider issues an ID token about the user and an access token for APIs. | `/.well-known/openid-configuration` | SAML, an older XML-based protocol |
| JWT | A signed JSON Web Token: header, payload (claims) and signature, base64url-encoded and joined with dots. | `cut -d. -f1 \| base64 -d` | An encrypted token: anyone can read the payload |
| Claims | The fields in a token: `iss` (issuer), `aud` (audience), `exp` (expiry), `preferred_username`, `groups`. | `preferred_username` | Scopes, which ask for claims |
| ID token vs access token | The ID token tells the app who logged in; the access token is sent to APIs as a Bearer token. | `access_token` | Each other |
| Authorization code flow (PKCE) | The browser login flow: the app gets a short code, then swaps it for tokens; PKCE protects the swap. | `PKCE` | The password grant, used only for lab tests |

Also used here: Secret (M2), NodePort host ports (M1), Helm (M1).

<a id="m15"></a>
### M15 · API gateway: APISIX, with TLS and tokens

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| API gateway | One entry point for APIs that adds authentication, rate limits and routing at the edge. | Exercise 1 "Install APISIX" | A service mesh (M10), which works between services |
| Apache APISIX | The API gateway used here, built on NGINX and Lua with plugins; its configuration lives in etcd. | `apisix` | Envoy Gateway (M9) |
| APISIX Ingress Controller | Watches Kubernetes resources and writes them into APISIX's configuration. | `ingressClassName` | APISIX itself, the data plane |
| Ingress | The original Kubernetes HTTP routing resource (host and path to Service). | `kind: Ingress` | Gateway API (M9), its successor |
| ApisixRoute | APISIX's own route resource: matches plus plugins per route. | `ApisixRoute` | An HTTPRoute (M9) |
| Plugin | A function APISIX runs on matching requests (authentication, rate limiting, header changes …). | `plugin` | A Helm plugin |
| ApisixConsumer / key-auth | A consumer is a known caller; `key-auth` requires its API key in the `apikey` header. | `apikey` | A user in Keycloak |
| limit-count | A plugin that allows N requests per window and answers `429` after that. | `limit-count` | `401`, which means not authenticated |
| ApisixTls | Tells APISIX which TLS Secret to serve for which host names (TLS terminates at the gateway). | `ApisixTls` | mTLS (M10) |
| openid-connect plugin | Validates Bearer tokens from Keycloak at the gateway (`401` without a valid token). | `openid-connect` | Logging users in to an app (M14) |
| 401 vs 403 vs 429 | Not authenticated vs authenticated but not allowed vs too many requests. | `401` | Each other |

Also used here: TLS Secret and Certificate (M13), Keycloak, JWT, claims (M14), etcd (M1).

<a id="m16"></a>
### M16 · Upgrades and patching

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| Minor vs patch version | `1.36` → `1.37` is a minor upgrade (APIs can be removed); `1.36.4` → `1.36.7` is a patch. | `kubectl version` | A major version |
| Deprecated vs removed API | Deprecated: still served, with a warning. Removed: the API server rejects it. | `deprecated` | The resource kind, which continues under a new version |
| pluto | Finds manifests and Helm releases that use deprecated or removed API versions. | `pluto` | A linter for YAML style |
| Server-side dry run | The API server validates a manifest against its own API versions and admission, without storing anything. | `kubectl apply --dry-run=server` | `--dry-run=client`, which checks nothing on the server |
| `kubectl convert` | A kubectl plugin that rewrites manifests to a newer `apiVersion`; it only knows API versions its own release still has. | `kubectl convert` | A server dry run, which is what tells you whether fields changed too |
| Version skew policy | The kubelet may be up to three minors older than the API server, never newer. Upgrade the control plane first, one minor at a time. | `skew` | Client version: kubectl may differ by one minor |
| kubeadm | The tool that installs and upgrades kubeadm-based clusters such as kind's nodes. | `kubeadm upgrade plan` | kubectl |
| `kubeadm upgrade apply` / `node` | `apply` upgrades the first control-plane node; `node` upgrades the other nodes' configuration. | `kubeadm upgrade apply` | Upgrading the kubelet package, a separate step |
| Drain for upgrade | Before a node's kubelet is upgraded, its Pods are evicted; DaemonSet Pods stay (`--ignore-daemonsets`) and emptyDir data is lost (`--delete-emptydir-data`). | `--ignore-daemonsets --delete-emptydir-data` | Deleting the node |
| Uncordon | Mark a node schedulable again after its upgrade. | `kubectl uncordon` | Drain |
| OKE node pool upgrade / node cycling | Upgrade the control plane in OCI, then the node pool's version; cycling adds a new node (surge), drains an old one and deletes it, one node at a time (instructor demo). | `cycle` | Upgrading kind by hand |

Also used here: drain and PDB (M5), kubelet and static Pod (M1), node pool (M4).

## Day 5

<a id="m17"></a>
### M17 · Logging: from `kubectl logs` to a log pipeline

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| stdout / stderr logging | Containers write logs to their standard streams; the runtime stores them on the node. | `stdout` | Log files inside the container, which `kubectl logs` doesn't see |
| `kubectl logs` with labels | Reads several Pods at once; it shows 10 lines per Pod by default and opens at most 5 streams with `-f`. | `--max-log-requests` | One Pod's logs |
| `--prefix` | Puts `[pod/<name>/<container>]` in front of every line. | `--prefix` | `--timestamps` |
| `--since` / `--timestamps` | Limit by time; show the runtime's timestamp per line. | `--since` | `--tail` |
| `--previous` | The logs of the container's last run, before a restart. Needed after a crash. | `--previous` | The current container |
| Node log files | The kubelet keeps logs in `/var/log/pods/<ns>_<pod>_<uid>/<container>/0.log`, with symlinks in `/var/log/containers`. | `/var/log/pods` | Logs in an external store |
| Log rotation | The kubelet rotates log files by size; old lines are gone from `kubectl logs`. | rotation (Exercise 3) | Log retention in a backend |
| Node agent | A log shipper that runs as a DaemonSet and tails every node's log files. | `kubectl -n logging get ds fluent-bit` | A sidecar per Pod |
| Fluent Bit | The light log processor used here: inputs, parsers, filters (adds Kubernetes metadata) and outputs. | `parser` | Fluentd, its heavier predecessor |
| Structured logs (JSON) | One JSON object per line, so the pipeline can lift fields (`Merge_Log`) and search by them. | `Merge_Log` | Free text |
| Logs, metrics, traces | Events, numbers over time, and the path of one request; OpenTelemetry standardises collecting all three. | `OpenTelemetry` | Each other |
| OCI Logging | OCI's log service: an agent on each OKE node ships container logs to a log group. | `log group` | Fluent Bit on kind |

Also used here: DaemonSet (M1), liveness (M3), label selector (M5).

<a id="m18"></a>
### M18 · Helm chart authoring

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| Chart.yaml | The chart's metadata: name, chart `version`, `appVersion`, dependencies. | `Chart.yaml` | `values.yaml` |
| `version` vs `appVersion` | The chart's own version vs the version of the app it deploys. | `appVersion` | Each other |
| Template | A file in `templates/` with Go template code that Helm renders into a manifest. | `helm template` | A finished manifest |
| `.Values` / `.Release` | Built-in objects in templates: the merged values; the release name and namespace. | `.Values` | Environment variables |
| `_helpers.tpl` / named template | Reusable snippets defined with `define` and called with `include`. Files that start with `_` produce no manifest. | `_helpers.tpl` | A template that renders a resource |
| `toYaml` / `nindent` | Template functions: turn a value into YAML, then indent it to fit. | `nindent` | Plain string output |
| Values precedence | Chart defaults < `-f` files (in order) < `--set`: the last one wins. | `--set` | Merge order of Kubernetes patches |
| `helm lint` / `--dry-run` | Static checks of the chart; a dry run renders and has the API server validate without changing anything. | `helm lint` | `helm template`, which needs no cluster |
| values.schema.json | A JSON Schema that rejects wrong values (a typo, a wrong type) at install time. | `schema` | `helm lint` |
| Hook | A resource Helm runs at a lifecycle point (`pre-upgrade`, `post-install` …), e.g. a Job. | `hook` | An init container |
| `helm test` | Runs the chart's test Pods (hook `test`) against a release. | `helm test` | `helm lint` |
| Dependency / Chart.lock | Subcharts listed in Chart.yaml; `Chart.lock` pins the resolved versions. | `Chart.lock` | A container image |
| `helm package` / `helm push` | Pack the chart into a `.tgz` and push it to an OCI registry (`oci://` URL), here OCIR. | `oci://` | `podman push`, which pushes images |

Also used here: chart, values, release, revision, `helm rollback` (M7), OCIR and auth token (M2).

<a id="m19"></a>
### M19 · GitOps with Argo CD

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| GitOps | Git holds the desired state; an in-cluster agent pulls it and keeps the cluster equal to it. | Exercise 3 | CI pushing with `kubectl apply` |
| Gitea | The small Git server running in your kind cluster for the deploy repository. | `Gitea` | GitHub |
| Deploy repository | The Git repository with the chart and per-environment values that Argo CD watches. | `shop-deploy` | The application's source code repository |
| Argo CD | The GitOps controller (3.6) with a UI and the `argocd` CLI. | `argocd app` | Helm, which Argo CD uses to render the chart |
| Application | Argo CD's resource: which repository, path and revision go to which cluster and namespace. | `argocd app get` | A Helm release |
| Sync status (`Synced` / `OutOfSync`) | Whether the live objects match Git. | `OutOfSync` | Health |
| Health status (`Healthy` / `Progressing` / `Degraded` / `Missing`) | Whether the live objects work (Deployments available …). | `Healthy` | Sync status: an app can be `Synced` and `Degraded` |
| Automated sync | Argo CD applies new Git commits by itself. | `automated` | Self-heal |
| Self-heal | Argo CD undoes hand edits in the cluster that drift from Git. | Exercise 4.2 "A hand edit" | Automated sync, which reacts to Git changes |
| Prune | Deletes cluster objects that were removed from Git. | `prune` | Self-heal |
| Refresh | Make Argo CD re-read Git now instead of at the next poll. | `refresh` | Sync |
| ignoreDifferences | Fields Argo CD should not compare, e.g. replicas owned by an HPA (`RespectIgnoreDifferences=true` for sync too). | `ignoreDifferences` | Deleting the field from Git |
| `git revert` rollback | The GitOps rollback: a new commit that undoes the bad one, so Git stays the truth. | `git revert` | `argocd app rollback`, which conflicts with automated sync |
| AppProject | Limits which repositories, destinations and resource kinds Applications may use. | `destinations` | A Kubernetes namespace |

Also used here: HPA (M7), Helm chart and values (M18), Keycloak and OIDC (M14, instructor demo).

<a id="m20"></a>
### M20 · Capstone: how the tools fit together

M20 adds few new terms: it connects the tools you already know. Read the [picture in the guide](m20/README.md#the-picture) with these sections open.

| Term | What it is | Where you meet it in the lab | Don't confuse with |
|---|---|---|---|
| Platform | The shared tools a team builds on: here cert-manager, ESO, Keycloak, APISIX, Argo CD, Fluent Bit, all installed by `lab start m20`. | `lab start m20` | The application itself |
| Catch-up (`lab start mN`) | Rebuilds the state a module expects: what you would have done by hand in the earlier modules. | `lab start m20` | `lab cluster`, which only rebuilds an empty cluster |
| Release as a commit | Changing the image tag in the deploy repository and pushing it is the release; Argo CD does the rest. | Exercise 3.2 "The release is a commit" | Running `helm upgrade` by hand |
| Front door | The single HTTPS entry for users: APISIX with a cert-manager certificate and a Keycloak token check. | Exercise 4 "The front door" | A NodePort Service |
| 502 Bad Gateway | The gateway reached no working backend, e.g. a Service whose `targetPort` points where nothing listens. | `502` | `401` (no valid token) and `503` (no endpoints) |
| `Synced` and `Healthy` but broken | Argo CD can only check what the manifests and health checks see: a wrong port still looks `Healthy`. | `Health Status:      Healthy` | A working app |

Also used here: image and OCIR (M2), Helm chart (M18), Gitea and Argo CD (M19), APISIX and Ingress (M15), Keycloak and JWT (M14), Certificate (M13), HPA (M7), probes (M3), PDB (M5), EndpointSlice (M1), Fluent Bit (M17), OKE (M2).

---

<a id="index"></a>
## A-Z index

**0-9**  
[401 vs 403 vs 429](#m15) (M15)  

**0-9**  
[502 Bad Gateway](#m20) (M20)  

**A**  
[Access mode](#m11) (M11)  
[Aggregated ClusterRole](#m12) (M12)  
[Allocatable](#m3) (M3)  
[anti-affinity](#m6) (M6)  
[Apache APISIX](#m15) (M15)  
[API gateway](#m15) (M15)  
[API server (kube-apiserver)](#m1) (M1)  
[ApisixConsumer](#m15) (M15)  
[APISIX Ingress Controller](#m15) (M15)  
[ApisixRoute](#m15) (M15)  
[ApisixTls](#m15) (M15)  
[Application](#m19) (M19)  
[AppProject](#m19) (M19)  
[Argo CD](#m19) (M19)  
[Authentication vs authorization](#m12) (M12)  
[Authorization code flow (PKCE)](#m14) (M14)  
[AuthorizationPolicy](#m10) (M10)  
[Auth token](#m2) (M2)  
[Automated sync](#m19) (M19)  
[automountServiceAccountToken](#m12) (M12)  

**B**  
[Bound](#m11) (M11)  
[Bound ServiceAccount token](#m12) (M12)  
[BuildConfig](#m4) (M4)  

**C**  
[Canary split](#m9) (M9)  
[Catch-up (`lab start mN`)](#m20) (M20)  
[Certificate](#m13) (M13)  
[cert-manager](#m13) (M13)  
[Chart](#m7) (M7)  
[Chart.lock](#m18) (M18)  
[Chart.yaml](#m18) (M18)  
[Claims](#m14) (M14)  
[Client](#m14) (M14)  
[Client certificate user](#m12) (M12)  
[Cloud controller manager](#m4) (M4)  
[Cluster add-on](#m4) (M4)  
[ClusterIP](#m1) (M1)  
[ClusterIssuer](#m13) (M13)  
[ClusterRole](#m12) (M12)  
[ClusterRoleBinding](#m12) (M12)  
[ClusterSecretStore](#m13) (M13)  
[Compartment](#m2) (M2)  
[ConfigMap](#m2) (M2)  
[Containerfile](#m2) (M2)  
[Controller-manager](#m1) (M1)  
[Control plane](#m1) (M1)  
[cooldownPeriod](#m8) (M8)  
[Cordon](#m5) (M5)  
[CoreDNS](#m1) (M1)  
[CPU throttling](#m3) (M3)  
[CrashLoopBackOff](#m5) (M5)  
[Cron scaler](#m8) (M8)  
[Custom resource (CRD)](#m8) (M8)  

**D**  
[DaemonSet](#m1) (M1)  
[DaemonSet rolling update](#m6) (M6)  
[Default deny](#m12) (M12)  
[Dependency](#m18) (M18)  
[Deployment](#m2) (M2)  
[Deploy repository](#m19) (M19)  
[Deprecated vs removed API](#m16) (M16)  
[DestinationRule](#m10) (M10)  
[Developer Sandbox](#m4) (M4)  
[Distribution](#m4) (M4)  
[DN (distinguished name)](#m14) (M14)  
[drain](#m5) (M5)  
[Drain for upgrade](#m16) (M16)  
[`--dry-run`](#m18) (M18)  
[Dynamic provisioning](#m11) (M11)  

**E**  
[emptyDir](#m2) (M2)  
[EndpointSlice](#m1) (M1)  
[Enhanced cluster](#m4) (M4)  
[Envoy Gateway](#m9) (M9)  
[Envoy sidecar](#m10) (M10)  
[etcd](#m1) (M1)  
[Eviction](#m5) (M5)  
[`exceeded quota`](#m3) (M3)  
[External metrics API](#m8) (M8)  
[ExternalSecret](#m13) (M13)  
[External Secrets Operator (ESO)](#m13) (M13)  
[externalTrafficPolicy](#m9) (M9)  

**F**  
[Fault injection](#m10) (M10)  
[Flannel](#m4) (M4)  
[Fluent Bit](#m17) (M17)  
[Front door](#m20) (M20)  

**G**  
[Gateway](#m9) (M9)  
[Gateway API](#m9) (M9)  
[GatewayClass](#m9) (M9)  
[Gitea](#m19) (M19)  
[GitOps](#m19) (M19)  
[`git revert` rollback](#m19) (M19)  
[golden image](#m1) (M1)  

**H**  
[Headless Service](#m9) (M9)  
[Health status (`Healthy` / `Progressing` / `Degraded` / `Missing`)](#m19) (M19)  
[Helm](#m1) (M1)  
[`helm lint`](#m18) (M18)  
[`helm package`](#m18) (M18)  
[`helm push`](#m18) (M18)  
[`helm rollback`](#m7) (M7)  
[`helm template`](#m7) (M7)  
[`helm test`](#m18) (M18)  
[`_helpers.tpl`](#m18) (M18)  
[Hook](#m18) (M18)  
[HorizontalPodAutoscaler (HPA)](#m7) (M7)  
[HTTPRoute](#m9) (M9)  

**I**  
[ID token vs access token](#m14) (M14)  
[IgnoredDuringExecution](#m6) (M6)  
[ignoreDifferences](#m19) (M19)  
[Image layer](#m2) (M2)  
[ImagePullBackOff](#m2) (M2)  
[imagePullSecret](#m2) (M2)  
[ImageStream](#m4) (M4)  
[Immutable ConfigMap](#m2) (M2)  
[Impersonation (`--as`)](#m12) (M12)  
[Ingress](#m15) (M15)  
[Init container](#m2) (M2)  
[iptables mode](#m9) (M9)  
[Issuer](#m13) (M13)  
[`istioctl proxy-config`](#m10) (M10)  
[istiod](#m10) (M10)  

**J**  
[JWT](#m14) (M14)  

**K**  
[KEDA](#m8) (M8)  
[key-auth](#m15) (M15)  
[Keycloak](#m14) (M14)  
[kind](#m1) (M1)  
[`kind-lab`](#m1) (M1)  
[kubeadm](#m16) (M16)  
[`kubeadm upgrade apply`](#m16) (M16)  
[`kubectl auth can-i`](#m12) (M12)  
[kubectl context](#m1) (M1)  
[`kubectl convert`](#m16) (M16)  
[`kubectl logs` with labels](#m17) (M17)  
[`kubectl top`](#m7) (M7)  
[kubelet](#m1) (M1)  
[kube-proxy](#m1) (M1)  

**L**  
[Lab CA](#m13) (M13)  
[Label](#m5) (M5)  
[Label selector](#m5) (M5)  
[Lab VM](#m1) (M1)  
[LDAP](#m14) (M14)  
[limit-count](#m15) (M15)  
[LimitRange](#m3) (M3)  
[Liveness probe](#m3) (M3)  
[Local volume pinning](#m11) (M11)  
[Log rotation](#m17) (M17)  
[Logs, metrics, traces](#m17) (M17)  

**M**  
[Managed control plane](#m4) (M4)  
[maxSkew](#m6) (M6)  
[Metrics pipeline](#m7) (M7)  
[Metrics Server](#m1) (M1)  
[Minor vs patch version](#m16) (M16)  
[minReadySeconds](#m5) (M5)  
[mirror Pod](#m1) (M1)  
[mTLS](#m10) (M10)  

**N**  
[named template](#m18) (M18)  
[Namespace](#m3) (M3)  
[Native sidecar](#m2) (M2)  
[NetworkPolicy](#m12) (M12)  
[`nindent`](#m18) (M18)  
[Node](#m1) (M1)  
[`node`](#m16) (M16)  
[Node affinity](#m6) (M6)  
[Node agent](#m17) (M17)  
[node cycling](#m16) (M16)  
[Node log files](#m17) (M17)  
[Node pool](#m4) (M4)  
[NodePort](#m9) (M9)  
[NodePort host ports ≥ 30000](#m1) (M1)  
[nodeSelector](#m6) (M6)  
[NoExecute](#m6) (M6)  
[North-south vs east-west](#m9) (M9)  

**O**  
[`oc`](#m4) (M4)  
[OCI API signing key](#m2) (M2)  
[OCI Block Volume](#m11) (M11)  
[OCI image](#m2) (M2)  
[OCI Logging](#m17) (M17)  
[OCI Network Load Balancer](#m9) (M9)  
[OCIR](#m2) (M2)  
[OCI Vault](#m13) (M13)  
[OCNE](#m4) (M4)  
[OIDC (OpenID Connect)](#m14) (M14)  
[OKE](#m2) (M2)  
[`oke` context](#m2) (M2)  
[OKE node pool upgrade](#m16) (M16)  
[OOMKilled](#m3) (M3)  
[openid-connect plugin](#m15) (M15)  
[OpenLDAP](#m14) (M14)  
[OpenShift](#m4) (M4)  
[Operator](#m8) (M8)  
[Ordered start](#m11) (M11)  
[Orphan Pod](#m5) (M5)  
[Owner reference](#m1) (M1)  

**P**  
[PeerAuthentication (`STRICT` / `PERMISSIVE`)](#m10) (M10)  
[Pending](#m3) (M3)  
[PersistentVolumeClaim (PVC)](#m11) (M11)  
[PersistentVolume (PV)](#m11) (M11)  
[Platform](#m20) (M20)  
[Plugin](#m15) (M15)  
[pluto](#m16) (M16)  
[Pod](#m2) (M2)  
[Pod affinity](#m6) (M6)  
[Pod CIDR](#m1) (M1)  
[Pod conditions](#m5) (M5)  
[PodDisruptionBudget (PDB)](#m5) (M5)  
[Pod phase](#m5) (M5)  
[pollingInterval](#m8) (M8)  
[Preemption](#m6) (M6)  
[`--prefix`](#m17) (M17)  
[preStop hook](#m5) (M5)  
[`--previous`](#m17) (M17)  
[PriorityClass](#m6) (M6)  
[progressDeadlineSeconds](#m5) (M5)  
[Project](#m4) (M4)  
[Projected token volume](#m12) (M12)  
[Prune](#m19) (M19)  

**Q**  
[QoS class](#m3) (M3)  

**R**  
[Readiness probe](#m3) (M3)  
[Ready vs Running](#m3) (M3)  
[Realm](#m14) (M14)  
[Reclaim policy](#m11) (M11)  
[Reconciliation loop](#m1) (M1)  
[Recreate strategy](#m5) (M5)  
[Refresh](#m19) (M19)  
[refreshInterval](#m13) (M13)  
[Release](#m7) (M7)  
[`.Release`](#m18) (M18)  
[Release as a commit](#m20) (M20)  
[Release Secret](#m7) (M7)  
[renewBefore](#m13) (M13)  
[ReplicaSet](#m2) (M2)  
[Resource limit](#m3) (M3)  
[ResourceQuota](#m3) (M3)  
[Resource request](#m3) (M3)  
[resume](#m5) (M5)  
[Retries](#m10) (M10)  
[Revision](#m7) (M7)  
[Role](#m12) (M12)  
[RoleBinding](#m12) (M12)  
[rollback](#m2) (M2)  
[Rolling update](#m5) (M5)  
[Rollout](#m2) (M2)  
[Rollout pause](#m5) (M5)  
[Rootless Podman](#m1) (M1)  
[Route](#m4) (M4)  

**S**  
[ScaledJob](#m8) (M8)  
[ScaledObject](#m8) (M8)  
[Scale-down stabilization](#m7) (M7)  
[scaler](#m8) (M8)  
[Scale to zero](#m8) (M8)  
[SCC (`restricted-v2`)](#m4) (M4)  
[Scheduler (kube-scheduler)](#m1) (M1)  
[Seat number (`$NN`)](#m2) (M2)  
[Secret](#m2) (M2)  
[SecretStore](#m13) (M13)  
[Self-heal](#m19) (M19)  
[Server-side dry run](#m16) (M16)  
[Service](#m1) (M1)  
[ServiceAccount](#m12) (M12)  
[Service mesh](#m10) (M10)  
[Service types](#m2) (M2)  
[Sidecar injection](#m10) (M10)  
[SIGTERM and grace period](#m5) (M5)  
[`--since`](#m17) (M17)  
[SPIFFE identity](#m10) (M10)  
[SSH tunnel to localhost:13389](#m1) (M1)  
[Startup probe](#m3) (M3)  
[StatefulSet](#m11) (M11)  
[Static Pod](#m1) (M1)  
[stderr logging](#m17) (M17)  
[stdout](#m17) (M17)  
[StorageClass](#m4) (M4)  
[Structured logs (JSON)](#m17) (M17)  
[Subset](#m10) (M10)  
[`Synced` and `Healthy` but broken](#m20) (M20)  
[Sync status (`Synced` / `OutOfSync`)](#m19) (M19)  

**T**  
[Taint](#m6) (M6)  
[targetPort](#m2) (M2)  
[Target utilization](#m7) (M7)  
[Template](#m18) (M18)  
[Tenancy namespace](#m2) (M2)  
[The `lab` command](#m1) (M1)  
[Timeout](#m10) (M10)  
[`--timestamps`](#m17) (M17)  
[TLS Secret](#m13) (M13)  
[Toleration](#m6) (M6)  
[topologyKey](#m6) (M6)  
[Topology spread constraint](#m6) (M6)  
[`toYaml`](#m18) (M18)  
[trafficDistribution](#m9) (M9)  
[Trigger](#m8) (M8)  
[TriggerAuthentication](#m8) (M8)  

**U**  
[Uncordon](#m16) (M16)  
[Untolerated taint](#m6) (M6)  
[User federation](#m14) (M14)  

**V**  
[Values](#m7) (M7)  
[`.Values`](#m18) (M18)  
[Values precedence](#m18) (M18)  
[values.schema.json](#m18) (M18)  
[VCN-native pod networking](#m4) (M4)  
[Version skew policy](#m16) (M16)  
[`version` vs `appVersion`](#m18) (M18)  
[VirtualService](#m10) (M10)  
[volumeClaimTemplates](#m11) (M11)  

**W**  
[WaitForFirstConsumer](#m11) (M11)  
[whenUnsatisfiable](#m6) (M6)  
[Workload identity](#m13) (M13)  

**X**  
[xDS](#m10) (M10)

