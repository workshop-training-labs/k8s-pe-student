# M4 · Distributions: OKE, OCNE and OpenShift basics

Outline topics 1.3 and 1.5. You ask your kind cluster and the shared OKE cluster the same questions and compare the answers. Then you look at OKE from the OCI side, place Oracle Cloud Native Environment (OCNE) next to it, and deploy the course app on OpenShift (Red Hat Developer Sandbox). The break-fix moves a manifest that works on kind to OKE.

**Time:** about 1 hour 45 minutes (Exercise 1: 25 min, Exercise 2: 15 min, Exercise 3: 10 min, Exercise 4: 40 min, break-fix: 15 min).

Key terms: [GLOSSARY.md#m4](../GLOSSARY.md#m4)

**You need:** M2 done, including Exercises 8 and 9 on OKE (context `oke`, namespace `student$NN`, OCI CLI working). For Exercise 4: your Red Hat account with the **Developer Sandbox** activated (the pre-course email). Everything runs from your lab VM.

## Before you start

**Starting state:** kind cluster `lab` (M1), the `oke` context in your kubeconfig and a working OCI CLI (M2 Exercise 8), and on OKE your namespace `student$NN` with the `ocir-pull` Secret and the image `student$NN/web:1.0` in OCIR (M2 Exercise 9). M4 has no catch-up script: `lab start m4` prints "no catch-up step". The break-fix also needs `localhost/web:1.0` inside kind (M2 Exercise 1.5). If you ran `lab cluster` since M2, load it again: `rm -f /tmp/web-1.0.tar && podman save localhost/web:1.0 -o /tmp/web-1.0.tar && kind load image-archive /tmp/web-1.0.tar --name lab`.

```bash
lab status                         # cluster 'lab' with 4 of 4 nodes Ready?
lab update
echo $NN                           # your seat number, e.g. 07
kubectl config get-contexts -o name   # kind-lab and oke
oci os ns get                      # the OCI CLI still works
cp -r ~/lab/course/m4 ~/lab/work/ && cd ~/lab/work/m4
```

**Expected:**

```
07
kind-lab
oke
{
  "data": "<your tenancy namespace>"
}
```

If `oke` is missing or `oci os ns get` fails, redo M2 Exercise 8 first (10 minutes).

Every command in Exercise 1 names its cluster with `--context`, so you never have to switch, and you can't run something on the wrong cluster by accident.

## Exercise 1: One API, two clusters (1.3)

kind and OKE both run Kubernetes v1.36.4 and answer the same API. Everything a *distribution* adds or changes is around that API: who runs the control plane, what the nodes are, which runtime, network and storage come built in. You find each difference with the same `kubectl` command on both clusters.

**1.1 The nodes.**

```bash
kubectl --context kind-lab get nodes -o wide
kubectl --context oke get nodes -o wide
```

**Expected** (OKE node names are their private IPs; yours may differ):

```
NAME                STATUS   ROLES           AGE    VERSION   INTERNAL-IP   ...  OS-IMAGE                       KERNEL-VERSION                             CONTAINER-RUNTIME
lab-control-plane   Ready    control-plane   148m   v1.36.4   10.89.0.15    ...  Debian GNU/Linux 13 (trixie)   6.12.0-208.112.5.4.el9uek.x86_64 (amd64)   containerd://2.3.4
lab-worker          Ready    <none>          148m   v1.36.4   10.89.0.16    ...  Debian GNU/Linux 13 (trixie)   6.12.0-208.112.5.4.el9uek.x86_64 (amd64)   containerd://2.3.4
...
NAME          STATUS   ROLES   AGE     VERSION   INTERNAL-IP   ...  OS-IMAGE                   KERNEL-VERSION                             CONTAINER-RUNTIME
10.0.10.139   Ready    node    3d20h   v1.36.4   10.0.10.139   ...  Oracle Linux Server 8.10   5.15.0-325.221.6.6.el8uek.x86_64 (amd64)   cri-o://1.36.3-48.c6cc2c5b5b6.el8
10.0.10.75    Ready    node    3d20h   v1.36.4   10.0.10.75    ...  Oracle Linux Server 8.10   5.15.0-325.221.6.6.el8uek.x86_64 (amd64)   cri-o://1.36.3-48.c6cc2c5b5b6.el8
10.0.10.85    Ready    node    3d20h   v1.36.4   10.0.10.85    ...  Oracle Linux Server 8.10   5.15.0-325.221.6.6.el8uek.x86_64 (amd64)   cri-o://1.36.3-48.c6cc2c5b5b6.el8
```

Three differences in one table:

- **No control-plane node on OKE.** The API server, etcd, scheduler and controller manager run in Oracle's tenancy, not on nodes you can see.
- **Same Kubernetes version, different runtime.** kind uses containerd; OKE uses CRI-O. Your Pods don't notice: both speak the Container Runtime Interface (CRI) and run the same OCI images.
- **Different OS and kernel.** kind nodes are Debian containers sharing your VM's Oracle Linux 9 kernel (6.12). OKE nodes are Oracle Linux 8 VMs with their own kernel (5.15).

**1.2 Where does a node come from?** A cloud distribution ties each node to a cloud resource:

```bash
kubectl --context kind-lab get nodes -o custom-columns=NAME:.metadata.name,PROVIDER:.spec.providerID,PODCIDR:.spec.podCIDR
kubectl --context oke get nodes -o custom-columns=NAME:.metadata.name,PROVIDER:.spec.providerID,PODCIDR:.spec.podCIDR
kubectl --context oke get nodes -L node.kubernetes.io/instance-type,oci.oraclecloud.com/fault-domain
```

**Expected:**

```
NAME                PROVIDER                              PODCIDR
lab-control-plane   kind://podman/lab/lab-control-plane   10.244.0.0/24
lab-worker          kind://podman/lab/lab-worker          10.244.3.0/24
...
NAME          PROVIDER                                                                                         PODCIDR
10.0.10.139   ocid1.instance.oc1.ap-hyderabad-1.anuhsljrh6zwv6yc64iwor7josbtcp46tlkoezc5g27isdi673m2xuoshvbq   10.244.1.0/25
10.0.10.75    ocid1.instance.oc1.ap-hyderabad-1.anuhsljrh6zwv6ycynpcp2etjobjxpkknje77seqprckus6a6e7c2jg2i4cq   10.244.0.0/25
...
NAME          STATUS   ROLES   AGE     VERSION   INSTANCE-TYPE         FAULT-DOMAIN
10.0.10.139   Ready    node    3d20h   v1.36.4   VM.Standard.E5.Flex   FAULT-DOMAIN-2
10.0.10.75    Ready    node    3d20h   v1.36.4   VM.Standard.E5.Flex   FAULT-DOMAIN-1
10.0.10.85    Ready    node    3d20h   v1.36.4   VM.Standard.E5.Flex   FAULT-DOMAIN-3
```

`providerID` is the node's OCID: the **cloud controller manager** uses it to find the VM behind a node, to remove nodes whose VM is gone, and to create load balancers (M9). The labels it adds (shape, fault domain, zone) are what topology spread and affinity use (M6): the three workers sit in three fault domains, so spreading Pods across them survives a hardware failure. Both clusters give each node a slice of `10.244.0.0/16` for Pods: OKE here uses **flannel** (an overlay, like kind's kindnet). OKE can also run the VCN-native CNI, where every Pod gets a VCN IP.

**1.3 Capacity and allocatable.**

```bash
kubectl --context kind-lab get nodes -o custom-columns=NAME:.metadata.name,CPU:.status.capacity.cpu,ALLOC_CPU:.status.allocatable.cpu,MEM:.status.capacity.memory,ALLOC_MEM:.status.allocatable.memory
kubectl --context oke get nodes -o custom-columns=NAME:.metadata.name,CPU:.status.capacity.cpu,ALLOC_CPU:.status.allocatable.cpu,MEM:.status.capacity.memory,ALLOC_MEM:.status.allocatable.memory
```

**Expected:**

```
NAME                CPU   ALLOC_CPU   MEM          ALLOC_MEM
lab-control-plane   4     4           32390824Ki   32390824Ki
...
NAME          CPU   ALLOC_CPU   MEM          ALLOC_MEM
10.0.10.139   16    15783m      65540784Ki   60093104Ki
...
```

kind reports the whole VM on every node and reserves nothing. Each OKE node is an 8-OCPU (16 vCPU), 64 GB VM, and the kubelet keeps back about 220m CPU and 5 GiB of memory for the OS and itself (`kube-reserved`, `system-reserved`, eviction threshold). The scheduler only hands out **allocatable** (M3).

**1.4 Can you see the control plane?**

```bash
kubectl --context kind-lab get pods -n kube-system -o wide | head -5
kubectl --context oke get pods -n kube-system
kubectl --context oke auth can-i list pods -n kube-system
```

**Expected:**

```
NAME                                        READY   STATUS    RESTARTS   AGE    IP           NODE                ...
coredns-589f44dc88-8bjtt                    1/1     Running   0          148m   10.244.0.2   lab-control-plane   ...
coredns-589f44dc88-z7hc6                    1/1     Running   0          148m   10.244.0.4   lab-control-plane   ...
etcd-lab-control-plane                      1/1     Running   0          148m   10.89.0.15   lab-control-plane   ...
kindnet-9pq9d                               1/1     Running   0          148m   10.89.0.14   lab-worker3         ...
Error from server (Forbidden): pods is forbidden: User "ocid1.user.oc1..aaaa..." cannot list resource "pods" in API group "" in the namespace "kube-system"
no
```

On kind you're cluster-admin and etcd is a Pod you can read. On OKE you're one tenant among 25: your user (its OCID, from the token the OCI CLI made) is an admin of `student$NN` only, plus read access to nodes, storage classes and CRDs. etcd and the API server aren't Pods at all; Oracle runs, backs up and patches them.

**1.5 Storage that comes with the distribution.**

```bash
kubectl --context kind-lab get storageclass
kubectl --context oke get storageclass
```

**Expected:**

```
NAME                 PROVISIONER             RECLAIMPOLICY   VOLUMEBINDINGMODE      ALLOWVOLUMEEXPANSION   AGE
standard (default)   rancher.io/local-path   Delete          WaitForFirstConsumer   false                  148m
NAME               PROVISIONER                       RECLAIMPOLICY   VOLUMEBINDINGMODE      ALLOWVOLUMEEXPANSION   AGE
oci                oracle.com/oci                    Delete          Immediate              false                  3d20h
oci-bv (default)   blockvolume.csi.oraclecloud.com   Delete          WaitForFirstConsumer   true                   3d20h
```

A PersistentVolumeClaim that asks for `storageClassName: standard` works on kind and stays `Pending` on OKE: there's no such class. Leaving `storageClassName` out uses each cluster's default, which is a local directory on kind and an OCI Block Volume on OKE (M11; we don't create block volumes in class).

**1.6 Add-ons: what's installed besides Kubernetes.**

```bash
kubectl --context kind-lab get crd
kubectl --context oke get crd -o custom-columns=GROUP:.spec.group --no-headers | sort | uniq -c
```

**Expected:**

```
No resources found
      2 acme.cert-manager.io
      4 cert-manager.io
      2 extensions.istio.io
      9 networking.istio.io
      3 oci.oraclecloud.com
      3 security.istio.io
      1 telemetry.istio.io
```

Your kind cluster is plain Kubernetes: no CustomResourceDefinitions at all. OKE has cert-manager and Istio installed as **cluster add-ons** (Oracle installs and upgrades them), plus Oracle's own `oci.oraclecloud.com` types. A distribution is Kubernetes plus a set of choices like these.

**Why it matters:** "it's all Kubernetes" is true for the API and false for everything around it. Before you move a workload between platforms, check the runtime, the CNI, the storage classes, the CRDs and what your user may do. Exercise 5 shows what happens if you don't.

## Exercise 2: OKE from the OCI side (1.3)

The cluster is also an OCI resource with its own API. Students have `use clusters` in compartment `oke-lab`, which includes reading it.

**2.1 The cluster's settings.**

```bash
CLUSTER=$(kubectl config view --minify --context oke -o jsonpath='{.users[0].user.exec.args}' | grep -o 'ocid1.cluster[^"]*')
oci ce cluster get --cluster-id "$CLUSTER" --output table --query 'data.{name:name,version:"kubernetes-version",type:type,cni:"cluster-pod-network-options"[0]."cni-type",public:endpoints."public-endpoint",upgrades:"available-kubernetes-upgrades"}'
```

**Expected:**

```
+-----------------+------------+--------------------+------------------+------------------------+---------+
| cni             | name       | public             | type             | upgrades               | version |
+-----------------+------------+--------------------+------------------+------------------------+---------+
| FLANNEL_OVERLAY | k8s-pe-oke | 129.225.77.33:6443 | ENHANCED_CLUSTER | ['v1.37.0', 'v1.37.1'] | v1.36.4 |
+-----------------+------------+--------------------+------------------+------------------------+---------+
etag: <hash>--gzip
```

- `ENHANCED_CLUSTER`: OKE's paid tier (per cluster-hour) with add-ons, workload identity (M13) and a financially backed SLA. A `BASIC_CLUSTER` has a free control plane and fewer features.
- `public`: the API endpoint your kubeconfig talks to. Nodes are in a private subnet with no public IPs.
- `etag`: the resource version OCI uses for safe concurrent updates, like `resourceVersion` in Kubernetes.
- `upgrades`: the versions OKE offers from here. Upgrading the control plane is one OCI call; the nodes follow separately, pool by pool (M16).

**2.2 Add-ons and versions.**

```bash
oci ce cluster list-addons --cluster-id "$CLUSTER" --output table --query 'data[].{name:name,version:"current-installed-version"}'
oci ce cluster-options get --cluster-option-id all --query 'data."kubernetes-versions"' --output json | tr -d '\n '; echo
```

**Expected:**

```
+-------------------------+--------------------------+
| name                    | version                  |
+-------------------------+--------------------------+
| CertManager             | v1.21.3+261112           |
| CoreDNS                 | v1.12.2-fips-73          |
| Flannel                 | v0.27.3-r1-9581c01061a-1 |
| Istio                   | v1.30.4+261029           |
| KubeProxy               | v1.36.4+261103           |
| KubernetesMetricsServer | v0.9.0+261123            |
| NodeProblemDetector     | v0.8.20                  |
| NvidiaGpuPlugin         | v0.19.0+260417           |
| ObservabilityAgent      | v1.0.0                   |
+-------------------------+--------------------------+
["v1.34.0","v1.34.1","v1.34.2","v1.34.10","v1.35.0","v1.35.2","v1.36.0","v1.36.1","v1.36.4","v1.37.0","v1.37.1"]
```

Your versions may be newer: unless an add-on is pinned, OKE updates it automatically (CertManager and Metrics Server changed between 3 and 6 Dec). To see whether one is pinned:

```bash
oci ce cluster get-addon --cluster-id "$CLUSTER" --addon-name CertManager --query 'data.{pinned:version,installed:"current-installed-version"}'
```

**Expected:**

```
{
  "installed": "v1.21.3+261112",
  "pinned": null
}
```

`pinned` is `null` when OKE keeps the add-on up to date for you, and a version (for example `v1.30.4` for Istio on this cluster) when someone pinned it.

Even CoreDNS, kube-proxy and the CNI are add-ons Oracle versions and patches. On kind, the same components come with the node image and you upgrade them yourself by recreating the cluster. OKE offers only a few minor versions at a time (here 1.34 to 1.37), so a cluster that is never upgraded falls out of support within about a year.

**2.3 Who does what.** Read the table and answer the question under it.

| Task | kind (you) | OKE (managed) | OCNE (self-managed) |
|---|---|---|---|
| Run, back up and patch etcd and the API server | you | **Oracle** | you |
| Upgrade the control plane | recreate the cluster | one OCI call (you choose when) | `ocne cluster` upgrade (you) |
| Upgrade nodes | recreate the cluster | you replace or cycle node pools | you |
| Patch the node OS | n/a (your VM) | you (new node image) | you |
| CNI, CoreDNS, kube-proxy | built into the node image | add-ons Oracle versions | you choose and install |
| Your workloads, RBAC, quotas, network policy | you | **you** | you |

**Question:** your team runs on OKE and a CVE hits the API server. Who patches it, and who patches a CVE in your app's base image? (Answer at the end of Exercise 3.)

## Exercise 3: Where OCNE fits (1.3, reading)

**Oracle Cloud Native Environment (OCNE)** is Oracle's Kubernetes distribution for clusters **you run yourself**: on-premises, on bare metal, on other clouds, or on OCI VMs you manage. Version 2 installs clusters with the `ocne` CLI from an immutable node image (Oracle Container Host for Kubernetes), and adds an application catalog for components such as Istio or Prometheus.

| | OKE | OCNE | OpenShift |
|---|---|---|---|
| Where it runs | OCI only | anywhere (on-prem, edge, any cloud) | anywhere; also managed as ROSA, ARO, OSD |
| Who runs the control plane | Oracle | you | you (self-managed) or Red Hat / the cloud (managed) |
| Node OS | Oracle Linux | Oracle Container Host for Kubernetes | Red Hat Enterprise Linux CoreOS |
| Runtime | CRI-O | CRI-O | CRI-O |
| What's added on top | OCI integration: LB, block/file storage, IAM, Vault | catalog of add-ons, Oracle support | a full platform: builds, registry, Routes, console, Operators, strict security defaults |
| Choose it when… | you run on OCI and want the control plane managed | you must run Kubernetes outside a public cloud with Oracle support | you want one opinionated platform with developer tooling everywhere |

**Why it matters:** the distribution decides your operating model more than your workloads. On OKE you give up control of the control plane in exchange for not running it. On OCNE you keep full control and the full on-call duty.

<details>
<summary>Answer to the question in 2.3</summary>

Oracle patches the API server, because OKE manages the control plane (you still choose when to upgrade to a new Kubernetes version). Your team patches the app's base image and redeploys: nothing managed reaches into your images.

</details>

## Exercise 4: OpenShift on the Developer Sandbox (1.5)

OpenShift is Kubernetes plus a platform: a web console, a built-in image registry and builds, Routes for HTTP(S) entry, Projects, and strict security defaults. The **Developer Sandbox** gives you a project on a shared OpenShift cluster for 30 days. You aren't cluster-admin there, just as on OKE. About 15 minutes of typing; the build in 4.3 takes about a minute.

**4.1 Log in with `oc`.** Do the browser part in **Chrome on the VM** (bookmark the Sandbox page), so the token never leaves the VM. In the Sandbox, click **Launch** on the OpenShift tile, then your user name (top right) → **Copy login command** → log in again if asked → **Display Token**. Keep that page open: you need the token and the server URL.

First point this terminal at a separate kubeconfig file, so `oc login` can't touch your kind and OKE contexts:

```bash
export KUBECONFIG=$HOME/.kube/sandbox.kubeconfig        # this terminal only
echo $KUBECONFIG
```

**Expected:**

```
/home/student/.kube/sandbox.kubeconfig
```

Do this again in every new terminal you use for the Sandbox. If you skip it, `oc login` writes into `~/.kube/config` and makes the Sandbox your current context, and your prompt changes from `(kind-lab:...)` to an `openshiftapps` context (Troubleshooting has the recovery).

```bash
read -rp 'Server (https://api....:6443): ' SERVER
read -rsp 'Token (sha256~...): ' TOKEN; echo
oc login --server="$SERVER" --token="$TOKEN"; unset TOKEN
oc project "$(oc whoami)-dev"
oc whoami
oc project
```

**Expected:**

```
Logged into "https://api.<cluster>.p1.openshiftapps.com:6443" as "<your-user>" using the token provided.

You have access to the following projects and can switch between them with 'oc project <projectname>':

    openshift-virtualization-os-images
    sandbox-shared-models
    <your-user>-dev

Using project "".
Now using project "<your-user>-dev" on server "https://api.<cluster>.p1.openshiftapps.com:6443".
<your-user>
Using project "<your-user>-dev" on server "https://api.<cluster>.p1.openshiftapps.com:6443".
```

The two extra projects are shared, read-only ones (OpenShift Virtualization images and shared AI models). Yours is `<your-user>-dev`; because you can see three, `oc login` picks none, so you choose yours with `oc project`.

`oc` is `kubectl` plus OpenShift commands: every `kubectl` command you know works with `oc`, and `kubectl` itself works with this kubeconfig too.

**4.2 A Project is a namespace with rules around it.**

```bash
oc new-project m4-test
oc auth can-i create pods
oc get project $(oc project -q) -o json | jq -r '.metadata.annotations | to_entries[] | select(.key|test("uid-range|requester")) | "\(.key)=\(.value)"'
```

**Expected:**

```
Error from server (Forbidden): You may not request a new project via this API.
yes
openshift.io/requester=<your-user>
openshift.io/sa.scc.uid-range=1013390000/10000
```

On OpenShift you ask for a Project, and the platform creates the namespace with your role binding, quotas and a **UID range** (yours will differ). The Sandbox doesn't let you request more. Remember the UID range: it explains 4.5.

**4.3 Build the course app inside the cluster.** OpenShift has its own registry and build system. You upload the app's source folder; OpenShift builds it with the same Containerfile you used in M2.

```bash
oc new-build --name web --binary --strategy docker
oc patch bc/web --type=merge -p '{"spec":{"strategy":{"dockerStrategy":{"dockerfilePath":"Containerfile"}}}}'
oc start-build web --from-dir ~/lab/course/app/web --follow | tail -5
oc get imagestream web
```

**Expected** (about a minute; the middle of the build log is cut here):

```
    * A Docker build using binary input will be created
      * The resulting image will be pushed to image stream tag "web:latest"
      * A binary build was created, use 'oc start-build --from-dir' to trigger a new build

--> Creating resources with label build=web ...
    imagestream.image.openshift.io "web" created
    buildconfig.build.openshift.io "web" created
--> Success
buildconfig.build.openshift.io/web patched
Uploading directory "/home/student/lab/course/app/web" as binary input for the build ...
Copying config sha256:...
Writing manifest to image destination
Successfully pushed image-registry.openshift-image-registry.svc:5000/<your-user>-dev/web@sha256:...
Push successful
NAME   IMAGE REPOSITORY                                                                              TAGS     UPDATED
web    default-route-openshift-image-registry.apps.<cluster>.p1.openshiftapps.com/<your-user>-dev/web   latest   2 seconds ago
```

A **BuildConfig** describes how to build; a **Build** is one run; an **ImageStream** tracks the result in the internal registry. On kind and OKE you built with Podman and pushed yourself (M2).

**4.4 Deploy it and give it a Route.**

```bash
oc new-app web --name web -e APP_TITLE="Running on OpenShift"
oc rollout status deployment/web
oc create route edge web --service web
HOST=$(oc get route web -o jsonpath='{.spec.host}')
curl -s https://$HOST/api/info | jq -c '{title,pod,namespace}'
```

**Expected** (parts):

```
--> Found image 0f01d72 (46 seconds old) in image stream "<your-user>-dev/web" under tag "latest" for "web"
...
--> Success
    Application is not exposed. You can expose services to the outside world by executing one or more of the commands below:
     'oc expose service/web'
...
Waiting for deployment "web" rollout to finish: 0 of 1 updated replicas are available...
deployment "web" successfully rolled out
route.route.openshift.io/web created
{"title":"Running on OpenShift","pod":"web-74fd787d99-dqwmx","namespace":"unknown"}
```

`oc expose` would make a plain-HTTP Route; we create an `edge` Route instead to get TLS. **`"namespace":"unknown"`** is a lesson too: the app reads `POD_NAMESPACE`, which the manifest you wrote in M2 sets from the Downward API. `oc new-app` generated its own Deployment and doesn't set it. A generated manifest is quick; the one you own says exactly what the app gets.

A **Route** is OpenShift's HTTP(S) entry. It existed before Ingress, terminates TLS at the cluster's router (`edge`) and gives you a public host name with a valid certificate. On OKE you'd use a LoadBalancer Service or the Gateway API (M9).

**4.5 Security defaults: who does your container run as?**

```bash
oc get pod -l deployment=web -o jsonpath='{.items[0].metadata.annotations.openshift\.io/scc}'; echo
oc exec deploy/web -- id
podman run --rm localhost/web:1.0 id
```

**Expected** (the first UID comes from your range in 4.2):

```
restricted-v2
uid=1013390000(1013390000) gid=0(root) groups=0(root),1013390000
uid=10001(10001) gid=0(root) groups=0(root)
```

The image says `USER 10001`, yet OpenShift ran it as `1013390000`, a UID from your project's range. The **restricted-v2 SecurityContextConstraint** (SCC) forces a random non-root UID, drops all capabilities and blocks privilege escalation, for every Pod, by default. Our image works because it owns nothing and only needs to read its files. Many public images assume root:

```bash
oc run root-test --image=docker.io/library/nginx:1.27
sleep 20; oc get pod root-test; oc logs root-test | tail -1
```

**Expected** (STATUS is `Error` or `CrashLoopBackOff`: it alternates):

```
NAME        READY   STATUS   RESTARTS      AGE
root-test   0/1     Error    2 (14s ago)   21s
nginx: [emerg] mkdir() "/var/cache/nginx/client_temp" failed (13: Permission denied)
```

The same image runs fine on kind and OKE, where nothing stops a container from running as root. On OpenShift you choose a non-root image (`nginxinc/nginx-unprivileged`) or ask an admin for a different SCC. Kubernetes' own **Pod Security Admission** (`restricted` level) gives you similar rules on any cluster (M12).

**4.6 Clean up the Sandbox.** Name the kinds: `oc delete all` also walks deprecated kinds and prints warnings about them.

```bash
oc delete pod root-test
oc delete deployment,svc,route,bc,is -l app=web
oc delete bc,is -l build=web --ignore-not-found
oc get deployment,svc,route,bc,is,pods
unset KUBECONFIG                    # back to kind and OKE in this terminal
kubectl config current-context
```

**Expected** (the last two lines):

```
No resources found in <your-user>-dev namespace.
kind-lab
```

**Why it matters:** OpenShift's defaults (no root, no new projects without a request, builds and routes built in) are exactly the guard rails a platform team otherwise builds itself on plain Kubernetes. Moving to OpenShift is easy for workloads that already follow them and painful for those that don't.

## Break-fix challenge (15 minutes): "It works on kind"

`90-breakfix.yaml` is a Deployment that runs on your kind cluster. First see it work there:

```bash
kubectl --context kind-lab create namespace m4
kubectl --context kind-lab apply -f 90-breakfix.yaml
kubectl --context kind-lab -n m4 rollout status deploy/portable
```

**Expected:** `deployment "portable" successfully rolled out`, both Pods on `lab-worker`.

Now make it run on OKE, in your namespace, with 2/2 Pods ready. Rules: apply a copy of the file (`cp 90-breakfix.yaml portable-oke.yaml`), read every error message, and change only the copy. There are **three** reasons it fails on OKE, and each one shows up only after you fix the one before.

```bash
cp 90-breakfix.yaml portable-oke.yaml
kubectl --context oke apply -f portable-oke.yaml
```

<details>
<summary>Answer (try first)</summary>

1. **Forbidden.** The manifest hard-codes `namespace: m4`. On a shared cluster you may only write to your own namespace:

   ```
   Error from server (Forbidden): ... deployments.apps "portable" is forbidden: User "ocid1.user.oc1..aaaa..." cannot get resource "deployments" in API group "apps" in the namespace "m4"
   ```

   Fix: delete the `namespace:` line (the context's namespace `student$NN` is used).

2. **Pending.** The `nodeSelector` names a kind node. `kubectl --context oke get events --field-selector reason=FailedScheduling`:

   ```
   0/3 nodes are available: 3 node(s) didn't match Pod's node affinity/selector. ...
   ```

   Fix: delete the `nodeSelector` block. Select nodes by labels every cluster has (`kubernetes.io/arch`, `topology.kubernetes.io/zone`), never by a node name.

3. **ImagePullBackOff.** `localhost/web:1.0` exists only inside your kind nodes. On OKE, `localhost` is the node itself:

   ```
   Failed to pull image "localhost/web:1.0": RegistryUnavailable: unable to pull image: initializing source docker://localhost/web:1.0: pinging container registry localhost: Get "https://localhost/v2/": dial tcp [::1]:443: connect: connection refused
   ```

   Fix: use the image you pushed to OCIR in M2, with the pull secret:

   ```bash
   REG=ocir.ap-hyderabad-1.oci.oraclecloud.com; NS=$(oci os ns get --query data --raw-output)
   sed -i -e '/^  namespace: m4/d' -e '/nodeSelector:/,+1d' \
          -e "s#image: localhost/web:1.0#image: $REG/$NS/student$NN/web:1.0#" portable-oke.yaml
   sed -i 's#^    spec:#    spec:\n      imagePullSecrets:\n      - name: ocir-pull#' portable-oke.yaml
   kubectl --context oke apply -f portable-oke.yaml
   kubectl --context oke rollout status deploy/portable
   ```

   **Expected:** `deployment "portable" successfully rolled out`.

The lesson: a manifest is portable only if it avoids names that belong to one cluster: namespaces, node names, local image names, storage class names.

</details>

## Clean-up

```bash
kubectl --context oke delete deployment portable --ignore-not-found
kubectl --context kind-lab delete namespace m4
cd ~/lab/work && lab status
```

**Expected:** `deployment.apps "portable" deleted` (if you got that far) and `namespace "m4" deleted`. Keep the OCIR image, the `ocir-pull` Secret and your `oke` context: later modules use them. Your Sandbox stays active for 30 days; M4 is the only module that uses it.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `error: context "oke" does not exist` | M2 Exercise 8 not done on this VM | M2 8.1-8.3 (10 minutes) |
| `kubectl --context oke ...`: `Unauthorized` | OCI CLI key or config problem | `oci os ns get` and read the error; M2 troubleshooting |
| `oci ce ...`: `NotAuthorizedOrNotFound` | wrong region or cluster OCID | `echo $CLUSTER` (must start `ocid1.cluster`); the region in `~/.oci/config` must be `ap-hyderabad-1` |
| `oci ce cluster list-addons` is refused but `cluster get` works | your policy doesn't cover add-ons | tell the instructor; read the add-ons from the slide |
| `oc login`: `error: The token provided is invalid or expired` | Sandbox tokens last about a day | copy a new login command from the console |
| Your kind/OKE commands go to OpenShift; the prompt shows an `openshiftapps` context in a normal terminal | `oc login` ran without `export KUBECONFIG=...` (4.1) and wrote into `~/.kube/config` | While the Sandbox is current: `kubectl config view --minify --flatten > ~/.kube/sandbox.kubeconfig`, `chmod 600 ~/.kube/sandbox.kubeconfig`, `kubectl config use-context kind-lab`, then `kubectl config delete-context /api-<cluster>-p1-openshiftapps-com:6443/<your-user>`, `kubectl config delete-cluster api-<cluster>-p1-openshiftapps-com:6443`, `kubectl config delete-user <your-user>/api-<cluster>-p1-openshiftapps-com:6443` |
| `oc login` ends with `Using project "".` | the Sandbox gives you three projects, so none is picked | `oc project "$(oc whoami)-dev"` (4.1) |
| `oc new-project`: forbidden | the Sandbox allows only your own project | that's the point of 4.2; carry on |
| `oc start-build`: `no such file Containerfile` | the patch in 4.3 didn't apply | `oc get bc web -o yaml \| grep -i dockerfilePath` |
| After `unset KUBECONFIG`, kind and OKE are back but the Sandbox is gone | expected: the Sandbox lives in `~/.kube/sandbox.kubeconfig` | `export KUBECONFIG=$HOME/.kube/sandbox.kubeconfig` again |
| Break-fix on **kind**: `ImagePullBackOff` for `localhost/web:1.0` | the kind cluster was recreated (`lab cluster`) after M2, so the image is gone from the nodes | load it again (Before you start) |
| Break-fix: still `ImagePullBackOff` with the OCIR image | no `imagePullSecrets`, or `ocir-pull` missing | `kubectl --context oke get secret ocir-pull`; M2 9.5 |
