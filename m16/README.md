# M16 · Upgrades and patching: one minor version, by hand, without downtime

Outline topic 4.6. You check manifests for APIs the next version removes, build a small cluster on the previous Kubernetes minor (v1.35), and upgrade it to v1.36 the way kubeadm clusters are upgraded everywhere: control plane first, then one worker at a time, drained under a PodDisruptionBudget so the app stays up. Then your instructor shows the same steps as a managed upgrade on OKE.

**Time:** about 1 hour 45 minutes.

Key terms: [GLOSSARY.md#m16](../GLOSSARY.md#m16)

**You need:** the kind cluster `lab` (it stays as it is). M16 builds a second, small cluster `upg` next to it and deletes it in the clean-up.

## Before you start

```bash
lab status
cp -r ~/lab/course/m16 ~/lab/work/ && cd ~/lab/work/m16
kubectl version | grep -E 'Client|Server'
kubectl get nodes -o custom-columns=NODE:.metadata.name,KUBELET:.status.nodeInfo.kubeletVersion
```

**Expected:**

```
Client Version: v1.36.7
Server Version: v1.36.4
NODE                KUBELET
lab-control-plane   v1.36.4
lab-worker          v1.36.4
lab-worker2         v1.36.4
lab-worker3         v1.36.4
```

**The rules of an upgrade.** Kubernetes ships a minor version about every four months and supports the last three. You upgrade **one minor at a time** (1.35 → 1.36, never 1.35 → 1.37). The **control plane goes first**: kubelets may be up to three minors older than the API server, never newer. Each minor can **remove** old API versions, and a manifest that uses one is refused after the upgrade. So: check the manifests, upgrade the control plane, then the nodes.

## Exercise 1: Find APIs the next version removes

```bash
cat legacy/old-apis.yaml
pluto detect-files -d legacy -o wide
pluto detect-files -d legacy --target-versions k8s=v1.36.0 -o wide
```

**Expected:**

```
NAME     NAMESPACE   KIND                      VERSION               REPLACEMENT      DEPRECATED   DEPRECATED IN   REMOVED   REMOVED IN   ...
legacy   <UNKNOWN>   PodDisruptionBudget       policy/v1beta1        policy/v1        true         v1.21.0         true      v1.25.0      ...
legacy   <UNKNOWN>   HorizontalPodAutoscaler   autoscaling/v2beta2   autoscaling/v2   true         v1.23.0         false     v1.26.0      ...

NAME         NAMESPACE   KIND                      VERSION                   REPLACEMENT               DEPRECATED   DEPRECATED IN   REMOVED   REMOVED IN   ...
legacy       <UNKNOWN>   PodDisruptionBudget       policy/v1beta1            policy/v1                 true         v1.21.0         true      v1.25.0      ...
legacy       <UNKNOWN>   HorizontalPodAutoscaler   autoscaling/v2beta2       autoscaling/v2            true         v1.23.0         true      v1.26.0      ...
legacy-gpu   <UNKNOWN>   DeviceClass               resource.k8s.io/v1beta1   resource.k8s.io/v1beta2   true         v1.33.0         true      v1.36.0      ...
```

**Always give pluto the target version.** Without it, pluto compares against an old default and misses the DeviceClass, whose `v1beta1` API is removed in exactly v1.36.0. (pluto exits with code 4 when it finds removed APIs, so a CI pipeline can stop on it.)

**1.2 Fix them and let the API server check.**

```bash
mkdir -p fixed && cp legacy/old-apis.yaml fixed/
sed -i 's#policy/v1beta1#policy/v1#; s#autoscaling/v2beta2#autoscaling/v2#; s#resource.k8s.io/v1beta1#resource.k8s.io/v1#' fixed/old-apis.yaml
pluto detect-files -d fixed --target-versions k8s=v1.36.0
kubectl apply --dry-run=server -f fixed/old-apis.yaml
kubectl apply --dry-run=server -f legacy/old-apis.yaml
```

**Expected:**

```
There were no resources found with known deprecated apiVersions.
poddisruptionbudget.policy/legacy created (server dry run)
horizontalpodautoscaler.autoscaling/legacy created (server dry run)
deviceclass.resource.k8s.io/legacy-gpu created (server dry run)
resource mapping not found for name: "legacy" namespace: "" from "legacy/old-apis.yaml": no matches for kind "PodDisruptionBudget" in version "policy/v1beta1"
ensure CRDs are installed first
...
```

Here the fix is only the `apiVersion`; for some APIs fields changed too, and the server dry run is what tells you. (`kubectl convert` exists, but it only reads API versions its own release still knows: it fails on `autoscaling/v2beta2`.) `pluto detect-all-in-cluster --kube-context kind-lab --target-versions k8s=v1.36.0` and `pluto detect-helm …` check a running cluster and its Helm releases the same way.

## Exercise 2: A cluster on the previous minor

```bash
cat upg-cluster.yaml
kind create cluster --config upg-cluster.yaml
kubectl config current-context
kubectl wait --for=condition=Ready node --all --timeout=120s
kubectl get nodes
cat 01-app.yaml
kubectl apply -f 01-app.yaml
kubectl rollout status deploy/web --timeout=120s
kubectl get pods -o wide
kubectl get pdb web
```

**Expected** (about 50 seconds to create):

```
kind-upg
NAME                STATUS   ROLES           AGE   VERSION
upg-control-plane   Ready    control-plane   26s   v1.35.8
upg-worker          Ready    <none>          17s   v1.35.8
upg-worker2         Ready    <none>          17s   v1.35.8
deployment "web" successfully rolled out
NAME                   READY   STATUS    RESTARTS   AGE   IP           NODE
web-5b4df7cd55-hvwtb   1/1     Running   0          12s   10.244.1.2   upg-worker
web-5b4df7cd55-nt5r7   1/1     Running   0          12s   10.244.2.2   upg-worker2
NAME   MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS   AGE
web    1               N/A               1                     14s
```

`kind create` switched your context to `kind-upg`: every `kubectl` from now on talks to the new cluster (check the prompt or `kubectl config current-context` when in doubt). The app has one replica per worker, and the **PodDisruptionBudget** allows one disruption at a time.

**Get the new binaries.** A kubeadm upgrade needs the new `kubeadm` and `kubelet`. On a real server they come from the package repository (`dnf install kubeadm-1.36.4`); here you copy them from a node of your v1.36 cluster:

```bash
podman cp lab-control-plane:/usr/bin/kubeadm ./kubeadm
podman cp lab-control-plane:/usr/bin/kubelet ./kubelet
./kubeadm version -o short
```

**Expected:** `v1.36.4`.

## Exercise 3: Upgrade the control plane

**3.1 Plan.**

```bash
podman cp ./kubeadm upg-control-plane:/usr/bin/kubeadm
podman exec upg-control-plane kubeadm upgrade plan
```

**Expected** (excerpt):

```
[upgrade/versions] Cluster version: 1.35.8
[upgrade/versions] kubeadm version: v1.36.4
[upgrade/versions] Target version: v1.36.7
...
COMPONENT                 NODE                CURRENT   TARGET
kube-apiserver            upg-control-plane   v1.35.8   v1.36.7
...
	kubeadm upgrade apply v1.36.7
```

`upgrade plan` checks the cluster's health and lists what will change: API server, controller manager, scheduler, etcd, CoreDNS, kube-proxy. It suggests the newest v1.36 patch, but kubeadm can only go as far as **its own version**, v1.36.4 (the version of your `lab` cluster).

**3.2 Apply.**

```bash
podman exec upg-control-plane kubeadm upgrade apply v1.36.4 -y
kubectl version | grep Server
kubectl get nodes
```

**Expected** (about 3 minutes, mostly downloading the new control-plane images):

```
[upgrade/preflight] Pulling images required for setting up a Kubernetes cluster
...
[upgrade] SUCCESS! A control plane node of your cluster was upgraded to "v1.36.4".
Server Version: v1.36.4
NAME                STATUS   ROLES           AGE     VERSION
upg-control-plane   Ready    control-plane   4m7s    v1.35.8
upg-worker          Ready    <none>          3m58s   v1.35.8
upg-worker2         Ready    <none>          3m58s   v1.35.8
```

**Predict:** the API server is v1.36.4. Why does every node still say v1.35.8?

The `VERSION` column is the **kubelet's** version; `kubeadm upgrade apply` replaced only the control-plane Pods. A v1.36 API server with v1.35 kubelets is a supported skew, and the app kept running throughout.

**3.3 The control-plane node's kubelet.**

```bash
kubectl drain upg-control-plane --ignore-daemonsets --delete-emptydir-data
podman cp ./kubelet upg-control-plane:/usr/bin/kubelet
podman exec upg-control-plane systemctl restart kubelet
sleep 30                                                             # the new kubelet recreates the control-plane Pods
until kubectl get --raw /readyz >/dev/null 2>&1; do sleep 1; done    # then wait for the new API server
podman exec upg-control-plane crictl ps --name kube-apiserver
kubectl uncordon upg-control-plane
until kubectl get node upg-control-plane | grep -q v1.36.4; do sleep 2; done
kubectl get nodes
```

**Expected** (about 45 seconds, most of it the wait):

```
node/upg-control-plane drained
CONTAINER       IMAGE           CREATED          STATE     NAME             ATTEMPT   POD ID          POD
bd20db8ab0fe2   b0f70fa6ec47e   27 seconds ago   Running   kube-apiserver   1         c52b99c0616d6   kube-apiserver-upg-control-plane
node/upg-control-plane uncordoned
NAME                STATUS   ROLES           AGE     VERSION
upg-control-plane   Ready    control-plane   4m18s   v1.36.4
upg-worker          Ready    <none>          4m9s    v1.35.8
upg-worker2         Ready    <none>          4m9s    v1.35.8
```

**Drain** cordons the node (no new Pods) and evicts its Pods, respecting PodDisruptionBudgets; **uncordon** opens it again. Right after the restart the node may show the old version for a few seconds: the `until` line waits for the kubelet to report in. The new kubelet recreates the static Pods (API server, etcd, controller manager, scheduler): `crictl ps` shows a kube-apiserver container only seconds old. Without the 30-second wait, `/readyz` can still be answered by the old API server just before it's replaced, and the next commands fail with `Forbidden … cannot list resource "pods"` while the new one loads its permissions. If you see that, wait a few seconds and run the command again.

## Exercise 4: Upgrade the workers, one at a time

**4.1 First worker.**

```bash
kubectl drain upg-worker --ignore-daemonsets --delete-emptydir-data
kubectl get pods -o wide
podman cp ./kubeadm upg-worker:/usr/bin/kubeadm
podman exec upg-worker kubeadm upgrade node
podman cp ./kubelet upg-worker:/usr/bin/kubelet
podman exec upg-worker systemctl restart kubelet
kubectl uncordon upg-worker
until kubectl get node upg-worker | grep -q v1.36.4; do sleep 2; done
kubectl get nodes
```

**Expected:**

```
pod/web-5b4df7cd55-hvwtb evicted
node/upg-worker drained
NAME                   READY   STATUS    RESTARTS   AGE   IP           NODE
web-5b4df7cd55-67k6c   1/1     Running   0          8s    10.244.2.3   upg-worker2
web-5b4df7cd55-nt5r7   1/1     Running   0          3m    10.244.2.2   upg-worker2
...
[upgrade/addon] Skipping the addon/kube-proxy phase. Not a control plane node.
node/upg-worker uncordoned
NAME                STATUS   ROLES           AGE     VERSION
upg-control-plane   Ready    control-plane   6m      v1.36.4
upg-worker          Ready    <none>          6m      v1.36.4
upg-worker2         Ready    <none>          6m      v1.35.8
```

The evicted replica was recreated on the other worker before the drain finished, so one copy of the app was always serving. On a worker, `kubeadm upgrade node` updates only the kubelet's configuration.

**4.2 Second worker.** The same, for `upg-worker2`:

```bash
kubectl drain upg-worker2 --ignore-daemonsets --delete-emptydir-data
podman cp ./kubeadm upg-worker2:/usr/bin/kubeadm
podman exec upg-worker2 kubeadm upgrade node
podman cp ./kubelet upg-worker2:/usr/bin/kubelet
podman exec upg-worker2 systemctl restart kubelet
kubectl uncordon upg-worker2
until kubectl get node upg-worker2 | grep -q v1.36.4; do sleep 2; done
kubectl get nodes
kubectl get pods -o wide
```

**Expected:** all three nodes `v1.36.4`, both `web` Pods Running. The cluster went from v1.35 to v1.36 and the app never had zero replicas.

**Predict:** you'd drain a node that holds *both* replicas, with `minAvailable: 2`. What happens?

## Exercise 5 (instructor demo): the same upgrade on OKE

Your instructor shows this on the class cluster; you watch. On OKE, Oracle runs the control plane, so the steps shrink to two:

1. **Control plane:** pick a newer version for the cluster (Console, or `oci ce cluster update --kubernetes-version`). Oracle upgrades the API servers; the cluster stays reachable.
2. **Nodes:** upgrade the node pool's version, then **cycle** the nodes: OKE adds a new node (surge), cordons and drains an old one (respecting PodDisruptionBudgets), and deletes it, one node at a time. If a PodDisruptionBudget blocks a drain, OKE keeps retrying for the node pool's **eviction grace period** (60 minutes by default, and that's also the maximum). After that it either deletes the node anyway (only if "Force terminate after grace period" is selected) or stops: the work request fails and the node pool shows **Needs attention**. The break-fix below shows the kind of PDB that causes this.

The class cluster runs v1.36.4 and OKE offers v1.37.0 and v1.37.1, the same one-minor step you just did by hand. Your PDBs are what make node cycling safe; without them, a drain can take every replica at once.

## Break-fix challenge

On the upgraded `upg` cluster (it stays until the clean-up):

```bash
kubectl patch pdb web --type=merge -p '{"spec":{"minAvailable":2}}'
kubectl drain upg-worker --ignore-daemonsets --delete-emptydir-data --timeout=30s
```

**Symptom:** the drain never finishes; after 30 seconds it gives up, and `upg-worker` is left `SchedulingDisabled`. Find out why, and fix it.

<details><summary>Hint</summary>

`kubectl get pdb web`, and read the drain's error lines.

</details>

<details><summary>Answer</summary>

```
NAME   MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS   AGE
web    2               N/A               0                     5m16s
error when evicting pods/"web-788db487df-7hxlh" -n "default" (will retry after 5s): Cannot evict pod as it would violate the pod's disruption budget.
```

Two replicas and `minAvailable: 2` allow **zero** disruptions, so no eviction can ever succeed: the drain retries until its timeout. A PDB has to leave room for at least one disruption (`maxUnavailable: 1`, or `minAvailable` below the replica count). Fix it and finish:

```bash
kubectl patch pdb web --type=merge -p '{"spec":{"minAvailable":1}}'
kubectl drain upg-worker --ignore-daemonsets --delete-emptydir-data
kubectl uncordon upg-worker
```

On OKE the same PDB blocks node cycling at the drain step; the node pool's eviction settings (grace duration, force delete) decide what happens next.

</details>

## Clean-up

```bash
kind delete cluster --name upg
kubectl config use-context kind-lab
rm -f kubeadm kubelet
kind get clusters
```

**Expected** (about 10 seconds): `Deleted nodes: ["upg-worker" "upg-control-plane" "upg-worker2"]`, `Switched to context "kind-lab"`, and only `lab` left.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `kubectl` shows the `lab` nodes in Exercises 2-4 | context is `kind-lab` | `kubectl config use-context kind-upg` |
| `kubectl` shows only 3 nodes after M16 | context still `kind-upg` | `kubectl config use-context kind-lab` |
| `kind create cluster` downloads about 1 GB | node image not pre-pulled on this VM | wait (2-5 min) |
| `upgrade apply` stops at `Pulling images` for minutes | slow download from registry.k8s.io | wait; `podman exec upg-control-plane crictl images` shows progress |
| `upgrade apply v1.36.7` refuses: the version is higher than kubeadm's | used the version `upgrade plan` suggested | `apply v1.36.4` |
| `Forbidden … cannot get resource "nodes"` right after a kubelet restart | API server still starting | wait for `/readyz`, run it again |
| drain hangs | PDB allows 0 disruptions | see the break-fix |
| a new Pod stays `Pending` during a drain | no other node can take it (taints, spread rules, capacity) | `kubectl describe pod`; add capacity first |
