# M1 · Lab platform on Oracle Linux 9 and Kubernetes architecture

Outline topics: 1.1 Why orchestration, 1.2 Architecture, 1.13 Networking model, plus a preview of 2.7 Static Pods.

## Objectives

By the end of this lab each student can:

- Check how your lab VM is set up on Oracle Linux 9 for rootless kind, and explain what each setting is for.
- Build a 4-node kind cluster (1 control plane + 3 workers labelled with zones) and install Metrics Server with Helm 4.
- Map every control plane and node component to how it actually runs: static Pod, DaemonSet, Deployment or systemd unit.
- Trace a `kubectl apply` through the API server, etcd, controllers, scheduler and kubelet, using verbose logs and events.
- Break the scheduler, the controller-manager and a kubelet on purpose, and predict each symptom before seeing it.
- Explain the pod network model: per-node pod CIDRs, Service virtual IPs, kube-proxy rules and CoreDNS.

**Time:** about 2.5 hours (login and image checks 15 min, cluster 20 min, architecture tour 60 min, break-fix 45 min, networking 30 min).

Key terms: [GLOSSARY.md#m1](../GLOSSARY.md#m1)

**You need:** your lab VM's IP address, the shared SSH key `k8s-pe-student`, the `student` password, and your seat number (all on your sign-in slip).

## Before you start: log in to your lab VM

Your instructor gives you your VM's public IP, the shared private key (`k8s-pe-student`) and the `student` password.

```bash
# 1. Lock down the key (macOS/Linux). On Windows PowerShell instead:
#    icacls $env:USERPROFILE\.ssh\k8s-pe-student /inheritance:r /grant:r "$($env:USERNAME):R"
chmod 600 ~/.ssh/k8s-pe-student

# 2. SSH in, opening the Remote Desktop tunnel at the same time (keep this window open)
ssh -i ~/.ssh/k8s-pe-student -o ServerAliveInterval=30 -L 13389:127.0.0.1:3389 student@<VM_PUBLIC_IP>

# 3. On the VM, confirm who and where you are, and see your lab commands
whoami; hostname; free -g | head -2
lab help

# 4. Once only: save your two-digit seat number (from your slip) for all later labs
echo 'export NN=07' >> ~/.bashrc && source ~/.bashrc
```

**Expected:** `student`, then the VM name (`lab-vm-<n>`), then about 31 GB of total memory.

For the desktop, start the Remote Desktop client and connect to `localhost:13389` as `student` with the same password. Run the lab from a terminal in either window: SSH or the desktop's terminal.

The desktop has Google Chrome (the default browser, with a **Course** bookmark bar for the lab NodePorts and the docs) and VS Code.

### Optional: work from your laptop with VS Code Remote-SSH

If your laptop has VS Code, you can edit files and use a terminal on the lab VM in your laptop's own editor. Keep the Remote Desktop for browser UIs such as Argo CD and Keycloak.

1. On the laptop, install the **Remote - SSH** extension (`ms-vscode-remote.remote-ssh`).
2. Add this host to `~/.ssh/config` (Windows: `%USERPROFILE%\.ssh\config`), with your VM's IP:
   ```
   Host k8s-lab
     HostName <vm-ip>
     User student
     IdentityFile ~/.ssh/k8s-pe-student
     ServerAliveInterval 30
     LocalForward 13389 127.0.0.1:3389
   ```

3. Press F1, choose **Remote-SSH: Connect to Host…**, then `k8s-lab`, then **Open Folder** → `/home/student/lab`.
4. While connected, install the YAML, Kubernetes and Python extensions from the Extensions view. They install on the VM.

**Expected:** the first connection takes about a minute while the VS Code Server (about 70 MB) downloads to the VM. After that, the VS Code terminal (Terminal › New Terminal) opens as `student@lab-vm-<n>`. While VS Code is connected, `LocalForward` keeps the Remote Desktop tunnel open, so `localhost:13389` still works.

**If it fails:** "Permission denied (publickey)" means the `IdentityFile` path is wrong. On Windows, also run the `icacls` command from step 1 above. A connection that hangs at "Downloading VS Code Server" means the VM has no outbound internet, so tell your instructor.

## Exercises 0-4: Check how your VM is set up

Your VM comes ready for the course, so you don't install anything. Instead, confirm each setting and learn why rootless kind needs it.

```bash
cat ~/lab/VERSIONS.txt
kind version; kubectl version --client; helm version --short
echo $KIND_EXPERIMENTAL_PROVIDER
stat -fc %T /sys/fs/cgroup
cat /sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/cgroup.controllers
lsmod | grep nat
sysctl fs.inotify.max_user_watches fs.inotify.max_user_instances
loginctl show-user $USER -p Linger
podman images
```

**Expected:**

- `VERSIONS.txt` lists every tool, the `kindest/node` image, and a Kubernetes minor version that matches OKE.
- `podman`, then `cgroup2fs`.
- The controllers include cpuset, cpu, io, memory and pids.
- The iptable_nat and ip6table_nat modules are loaded.
- The inotify limits are 524288 and 512, and `Linger=yes`.
- `podman images` lists about 38 images, which is normal: two `kindest/node` images (the one for your cluster shows TAG `<none>` because it is pinned by digest; `v1.35.8` is kept for Module 16), the pre-pulled lab images (busybox, nginx, redis, python, rabbitmq, postgres, curl), and the images later modules need, listed in `~/lab/VERSIONS.txt`.

| Setting | Where the image sets it | Without it |
|---|---|---|
| cgroup v2 | Oracle Linux 9 default | Kubernetes 1.35+ node images won't start |
| Controller delegation | `/etc/systemd/system/user@.service.d/delegate.conf` | kind stops with "requires ... Delegate=yes" |
| iptables NAT modules | `/etc/modules-load.d/kind-iptables.conf` | kube-proxy and kindnet fail, and nodes stay NotReady |
| inotify limits | `/etc/sysctl.d/99-kind.conf` | "too many open files" in kubelets and Pods |
| Lingering | `loginctl enable-linger student` | The cluster dies when you log out |
| Podman provider | `/etc/profile.d/kind-podman.sh` | kind looks for Docker, which isn't installed |
| Short image names | `/etc/containers/registries.conf.d/99-k8s-lab.conf` | Podman refuses `nginx` and wants `docker.io/library/nginx` |

**Why it matters:** images you pull with Podman live on the VM, but kind nodes run their own containerd. That's why `lab cluster` loads the pre-pulled images into every new cluster: otherwise each node pulls them again from Docker Hub, which allows 100 anonymous pulls per 6 hours per IP.

## Exercise 5 — Create the multi-node cluster

```bash
cat ~/lab/cluster.yaml          # ~/lab/course/cluster.yaml wins if it exists
lab cluster
```

**What `lab`` cluster` does:**

1. Runs `kind create cluster --config <file> --wait 5m`.
2. If that fails, retries inside `systemd-run --scope --user -p Delegate=yes`.
3. Runs `lab images`, which loads the pre-pulled images into all four nodes.

**Expected:** `enabling experimental podman provider`, a series of checkmarks ending with `Joining worker nodes`, then `Loading 7 pre-pulled images into kind cluster 'lab'`, `Images loaded.` and four nodes. It takes 3-5 minutes (about 1.5 for the cluster, the rest for loading the images). Run `lab cluster` again any time you want a fresh cluster: it asks before deleting the old one.

```bash
kubectl cluster-info
kubectl get nodes -o wide -L topology.kubernetes.io/zone
podman ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
```

**Expected:** four nodes `Ready` (give them up to 60 s), workers showing zone-a, zone-b and zone-c, and four Podman containers named `lab-control-plane`, `lab-worker`, `lab-worker2` and `lab-worker3`. The control plane container publishes 30080, 30443, 30090, 30091 and a random high port for the API server (6443 inside).

**Discussion:** a "node" here is a privileged container running systemd, containerd and the kubelet. What does that mean for kernel features, node resources and `kubectl top`?

## Exercise 6 — Install Metrics Server with Helm

```bash
# The chart comes with the image (~/lab/charts): no download, so the whole class at once
# don't depend on GitHub's release servers, which time out now and then.
helm upgrade --install metrics-server ~/lab/charts/metrics-server-*.tgz \
  --namespace kube-system \
  --set 'args={--kubelet-insecure-tls}' \
  --wait
kubectl -n kube-system rollout status deploy/metrics-server
sleep 60; kubectl top nodes
```

**Expected:** CPU and memory for all four nodes.

**Why `--kubelet-insecure-tls`?** kind kubelets serve self-signed certificates, which Metrics Server can't verify. That's fine in a lab. On OKE you don't need the flag.

## Exercise 7 — Tour the architecture

**7.1 Inside a node.**

```bash
podman exec lab-control-plane systemctl is-active kubelet containerd
podman exec lab-control-plane ls /etc/kubernetes/manifests
podman exec lab-control-plane crictl ps
podman exec lab-worker crictl ps
```

**Expected:** `active active`; four manifests (`etcd.yaml`, `kube-apiserver.yaml`, `kube-controller-manager.yaml`, `kube-scheduler.yaml`); on the control plane, the containers for those four plus kube-proxy, kindnet-cni, CoreDNS and local-path-provisioner; on a worker, only kube-proxy, kindnet and workload Pods.

**7.2 Fill in the component map.** Use `kubectl get pods,ds,deploy -n kube-system -o wide` and `kubectl get pods -A -o wide`. Fill in the two right-hand columns:

| Component | How it runs | Which nodes |
|---|---|---|
| kube-apiserver |  |  |
| etcd |  |  |
| kube-scheduler |  |  |
| kube-controller-manager |  |  |
| cloud-controller-manager |  |  |
| kubelet |  |  |
| containerd |  |  |
| kube-proxy |  |  |
| kindnet (CNI) |  |  |
| CoreDNS |  |  |
| metrics-server |  |  |
| local-path-provisioner |  |  |

**7.3 Static Pods are mirror Pods.**

```bash
kubectl -n kube-system get pod kube-apiserver-lab-control-plane \
  -o jsonpath='{.metadata.ownerReferences[0].kind}{"/"}{.metadata.ownerReferences[0].name}{"\n"}'
kubectl -n kube-system get pod kube-apiserver-lab-control-plane \
  -o jsonpath='{.metadata.annotations.kubernetes\.io/config\.source}{"\n"}'
```

**Expected:** `Node/lab-control-plane` and `file`. The kubelet owns these Pods; the API object is only a read-only mirror. You'll see what that means in Exercise 9.

**7.4 API server health and discovery.**

```bash
kubectl get --raw='/readyz?verbose' | tail -4
kubectl api-resources --namespaced=true | wc -l
kubectl api-versions | grep -E '^apps|^autoscaling|^batch'
```

**7.5 Look inside etcd.**

```bash
kubectl -n kube-system exec etcd-lab-control-plane -- etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  get /registry/namespaces --prefix --keys-only
```

**Expected:** `/registry/namespaces/default`, `kube-node-lease`, `kube-public`, `kube-system` and `local-path-storage`.

**Why it matters:** only the API server talks to etcd. Secrets are stored here unencrypted unless an EncryptionConfiguration is set; this comes back in topic 1.9. On OKE, etcd is managed and invisible.

## Exercise 8 — Life of a `kubectl apply` and the reconciliation loop

**8.1 Watch the HTTP calls.**

```bash
kubectl create namespace m1
kubectl config set-context --current --namespace=m1
kubectl create deployment web --image=docker.io/library/nginx:stable \
  --replicas=3 --dry-run=client -o yaml > ~/lab/work/web.yaml
kubectl apply -f ~/lab/work/web.yaml -v=6 2>&1 | grep -oE 'verb="[A-Z]+" url="[^"]+/deployments[^"]*" status="[^"]+"'
```

**Expected** (kubectl 1.36 logs each request as `verb=... url=... status=...`):

```
verb="GET" url="https://127.0.0.1:<port>/apis/apps/v1/namespaces/m1/deployments/web" status="404 Not Found"
verb="POST" url="https://127.0.0.1:<port>/apis/apps/v1/namespaces/m1/deployments?fieldManager=kubectl-client-side-apply&fieldValidation=Strict" status="201 Created"
```

Three short experiments with the same filter:

*A. The same apply again.*

```bash
kubectl apply -f ~/lab/work/web.yaml -v=6 2>&1 | grep -oE 'verb="[A-Z]+" url="[^"]+/deployments[^"]*" status="[^"]+"'
```

**Expected:** only `verb="GET" ... status="200 OK"`. kubectl compared the file with the live object, found nothing to change and sent nothing. Why it matters: `apply` is idempotent, so pipelines can run it on every commit.

*B. Change one field.*

```bash
sed -i 's/replicas: 3/replicas: 4/' ~/lab/work/web.yaml
kubectl apply -f ~/lab/work/web.yaml -v=6 2>&1 | grep -oE 'verb="[A-Z]+" url="[^"]+/deployments[^"]*" status="[^"]+"'
sed -i 's/replicas: 4/replicas: 3/' ~/lab/work/web.yaml && kubectl apply -f ~/lab/work/web.yaml     # back to 3
```

**Expected:** `GET ... 200 OK`, then `verb="PATCH" url=".../deployments/web?fieldManager=kubectl-client-side-apply&fieldValidation=Strict" status="200 OK"`. Only the difference is sent, not the whole object. Why it matters: two tools that each own different fields don't overwrite each other's changes.

*C. All requests, not just Deployments.*

```bash
kubectl apply -f ~/lab/work/web.yaml -v=6 2>&1 | grep -oE 'verb="[A-Z]+" url="[^"]+" status="[^"]+"'
```

**Expected:** also `GET .../openapi/v3` and `GET .../openapi/v3/apis/apps/v1?hash=...`: the schema kubectl validates your YAML against (`fieldValidation=Strict`) and uses to build the patch. kubectl caches it in `~/.kube/cache`, so after a first download you may also see `GET .../api` and `.../apis` only once. Why it matters: a typo in a field name is caught here, before anything reaches the cluster.

**8.2 Who did what?**

```bash
kubectl get events --sort-by=.lastTimestamp \
  -o custom-columns=REASON:.reason,FROM:.reportingComponent,OBJECT:.involvedObject.kind,MESSAGE:.message
```

`FROM` uses `reportingComponent`: the scheduler writes its events through the newer events API, which leaves the old `source.component` field empty. Match each reason to a component: `ScalingReplicaSet` (deployment controller in kube-controller-manager), `SuccessfulCreate` (ReplicaSet controller), `Scheduled` (default-scheduler), and `Pulling`, `Pulled`, `Created`, `Started` (kubelet). The scheduler only writes `spec.nodeName`; the kubelet on that node does the rest.

**8.3 The ownership chain.**

```bash
kubectl get deploy,rs,pods -o wide
kubectl get pods -l app=web -o jsonpath='{range .items[*]}{.metadata.name}{" -> "}{.metadata.ownerReferences[0].kind}/{.metadata.ownerReferences[0].name}{"\n"}{end}'
```

**8.4 Self-healing.** In a second terminal, run `kubectl get pods -w`. In the first:

```bash
kubectl delete $(kubectl get pod -l app=web -o name | head -1) --wait=false
```

**Expected:** the deleted Pod goes to `Terminating` and a new Pod with a new name appears within a second or two.

**8.5 Imperative drift versus declared state.**

```bash
kubectl scale deploy web --replicas=5
kubectl get deploy web                      # 5/5
kubectl apply -f ~/lab/work/web.yaml
kubectl get deploy web                      # back to 3/3
```

**Discussion:** nothing put the replicas back on its own here; *you* re-applied the file. On Day 5, Argo CD's self-heal does this continuously from Git.

## Exercise 9 — Break the control plane on purpose

Before each step, write down the symptom you expect, then check.

**9.1 No scheduler.**

```bash
podman exec lab-control-plane mv /etc/kubernetes/manifests/kube-scheduler.yaml /root/
sleep 20
kubectl -n kube-system get pods -l component=kube-scheduler     # gone
kubectl run lonely --image=docker.io/library/nginx:stable
kubectl get pod lonely -o wide                                  # Pending, NODE <none>
kubectl describe pod lonely | sed -n '/Events/,$p'              # no events at all
```

Try to `kubectl delete` the scheduler's mirror Pod while it's still running (repeat the move after restoring if you missed it): the Pod comes straight back, because the kubelet recreates it from the file.

Restore it:

```bash
podman exec lab-control-plane mv /root/kube-scheduler.yaml /etc/kubernetes/manifests/
kubectl get pod lonely -o wide -w          # gets a node within ~30 s; Ctrl-C
```

**9.2 No controller-manager.**

```bash
podman exec lab-control-plane mv /etc/kubernetes/manifests/kube-controller-manager.yaml /root/
sleep 20
kubectl delete pod -l app=web
kubectl get pods -l app=web                # no web Pods come back
kubectl get deploy web                     # status may still claim 3 ready: it's stale
```

**Why it matters:** status fields are written by controllers. With the controller gone, the status stops being true. Restore it:

```bash
podman exec lab-control-plane mv /root/kube-controller-manager.yaml /etc/kubernetes/manifests/
kubectl get pods -l app=web -w             # three new Pods; Ctrl-C
```

**9.3 A node loses its kubelet.**

```bash
podman exec lab-worker3 systemctl stop kubelet
kubectl get nodes -w                       # lab-worker3 NotReady after ~40-50 s; Ctrl-C
kubectl describe node lab-worker3 | grep -A3 -E '^Taints|^Conditions'
```

**Expected:** the taints `node.kubernetes.io/unreachable:NoExecute` and `NoSchedule`, and conditions showing `Unknown` ("Kubelet stopped posting node status"). Pods on that node are evicted after their default `tolerationSeconds: 300`. Look for it with `kubectl get pod <pod> -o yaml | grep -A4 tolerations`.

Which Pods are on the broken node, and what happens to them?

```bash
kubectl get pods -A -o wide --field-selector spec.nodeName=lab-worker3
kubectl get pods -A -o custom-columns='NS:.metadata.namespace,POD:.metadata.name,NODE:.spec.nodeName,PHASE:.status.phase,READY:.status.conditions[?(@.type=="Ready")].status' | grep -E 'NODE|lab-worker3'
```

Optional, if you have 6 minutes: in your second terminal run `kubectl get pods -o wide -w` and watch. Otherwise read the table. Predict first, then compare (measured on a lab VM):

| Time after `systemctl stop kubelet` | Node | Pods on lab-worker3 |
|---|---|---|
| 0-40 s | `Ready` | `Running`, Ready `True`: nobody has noticed yet |
| about 40-60 s | `NotReady` | still `Running`, but Ready `False`: removed from Service endpoints. The containers still run; only the kubelet stopped |
| about 6 min (5 min after NotReady) | `NotReady` | your `web` Pod turns `Terminating` and a replacement starts on another worker (the default toleration `unreachable:NoExecute` for 300 s ran out) |
| until the kubelet returns | `NotReady` | stuck in `Terminating`: deleting needs the kubelet to confirm, and Kubernetes never assumes a silent node is dead |
| always | | the DaemonSet Pods (`kindnet`, `kube-proxy`) are never evicted |

Why it matters: on a NotReady node the status column lies (`Running` is the last thing the kubelet reported), eviction takes 5 minutes by default, and a Pod stuck in `Terminating` is deliberate safety: two copies of a database must never run at once. On OKE, the cloud controller deletes the Node object when the VM is really gone, and the Pods go with it.

```bash
podman exec lab-worker3 systemctl start kubelet
kubectl get nodes                          # Ready again
```

Any Pod stuck in `Terminating` disappears within about 30 seconds once the kubelet is back.

## Exercise 10 — The networking model

**10.1 Pod CIDRs and Pod IPs.**

```bash
kubectl get nodes -o custom-columns=NODE:.metadata.name,POD_CIDR:.spec.podCIDR
kubectl get pods -l app=web -o wide
```

**Expected:** each node has its own /24 from 10.244.0.0/16, and each Pod's IP falls inside its node's range.

**10.2 Services, EndpointSlices and DNS.**

```bash
kubectl expose deploy web --port=80
kubectl get svc web
kubectl get endpointslices -l kubernetes.io/service-name=web
kubectl run net --rm -it --image=docker.io/library/busybox:latest -- sh
```

Inside the busybox shell:

```sh
cat /etc/resolv.conf                    # nameserver = kube-dns ClusterIP, search m1.svc.cluster.local ...
nslookup web.m1.svc.cluster.local        # the Service ClusterIP (10.96.x.x)
wget -qS -O /dev/null http://web 2>&1 | head -1                       # HTTP/1.1 200 OK
wget -qS -O /dev/null http://<POD_IP_ON_ANOTHER_NODE> 2>&1 | head -1  # Pod to Pod across nodes, no NAT
exit
```

**10.3 How a ClusterIP becomes a Pod IP.**

```bash
kubectl -n kube-system get cm kube-proxy -o jsonpath='{.data.config\.conf}' | grep -E '^mode'
SVC_IP=$(kubectl get svc web -o jsonpath='{.spec.clusterIP}')
podman exec lab-worker iptables-save -t nat | grep "$SVC_IP"
```

**Expected:** `mode: iptables` and a `KUBE-SERVICES` rule jumping to a `KUBE-SVC-...` chain. If the mode is `nftables`, use `podman exec lab-worker nft list ruleset | grep "$SVC_IP"` instead. The ClusterIP exists only as rules on every node; no interface carries it.

**10.4 Reach the app from the VM.**

```bash
kubectl patch svc web -p '{"spec":{"type":"NodePort","ports":[{"port":80,"nodePort":30080}]}}'
curl -sI http://localhost:30080 | head -1  # HTTP/1.1 200 OK
```

The path is VM port 30080, then Podman's port forward, then the control-plane container's port 30080, then the NodePort rule, then a web Pod on any node.

## Exercise 11 — Break-fix challenges

Each challenge breaks your own cluster. Open the box, run the command **without reading it closely**, close the box, then diagnose using only `kubectl`, `podman` and `crictl`. The fix is in the second box: open it only when you're done or stuck.

**Challenge A — "kubectl is dead".**

<details><summary>Break it</summary>

```bash
podman exec lab-control-plane sed -i 's/--secure-port=6443/--secure-port=6444/' /etc/kubernetes/manifests/kube-apiserver.yaml
```
</details>

*Symptom:* `kubectl get nodes` fails with `connection reset`, `connection refused` or `EOF`.

<details><summary>Diagnosis and fix</summary>

`podman ps` shows the node container is up. `crictl` exists only inside the node containers, so run it through `podman exec`:

```bash
podman exec lab-control-plane crictl ps -a | grep apiserver
podman exec lab-control-plane crictl logs --tail 20 <CONTAINER-ID>     # the first column, not the IMAGE column
podman exec lab-control-plane grep -n -E 'secure-port|port: ' /etc/kubernetes/manifests/kube-apiserver.yaml
```

The apiserver is `Running` (ATTEMPT `0`): the kubelet restarted the static Pod when the manifest changed. But it now serves on 6444, while Podman forwards your kubeconfig's port to 6443. Its logs don't mention the port, but the manifest grep shows `--secure-port=6444`. Its health probes still aim at the old port, but the startup probe allows about 4 minutes, so for the first minutes nothing restarts. "Running" is not "reachable". Fix:

```bash
podman exec lab-control-plane sed -i 's/--secure-port=6444/--secure-port=6443/' /etc/kubernetes/manifests/kube-apiserver.yaml
```

Wait about 10-30 s.
</details>

**Challenge B — "a worker went NotReady".**

<details><summary>Break it</summary>

```bash
podman exec lab-worker2 systemctl stop containerd
```
</details>

*Symptom:* `lab-worker2 NotReady`.

<details><summary>Diagnosis and fix</summary>

`kubectl describe node lab-worker2` shows a container runtime condition message, then `podman exec lab-worker2 systemctl status containerd`. Fix: `podman exec lab-worker2 systemctl start containerd`.
</details>

## Exercise 12 — Reset, reboot and bandwidth tips

```bash
kubectl config set-context --current --namespace=default
kubectl delete namespace m1          # leave the cluster up for M2

# Fresh cluster any time (asks before deleting the old one):
lab cluster

# Collect logs for the instructor:
kind export logs ~/lab/work/kind-logs --name lab
```

**Note:** clusters on rootless Podman don't reliably survive a VM reboot, because node container IPs can change. Treat the cluster as disposable: recreating it from `~/lab/cluster.yaml` with `lab cluster` takes 3-5 minutes.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `requires setting systemd property "Delegate=yes"` | An SSH session opened before the delegation took effect, or a bad image | Log out completely and back in. If it persists, tell the instructor: the image needs checking |
| Nodes stuck `NotReady`, kube-proxy crashlooping | iptables NAT modules not loaded | Ask the instructor (needs root on the VM), then run `lab cluster` |
| `too many open files` in kubelet or Pod logs | inotify limits | Ask the instructor (needs root on the VM), then run `lab cluster` |
| Cluster gone after a VM stop or reboot | Rootless kind clusters don't survive restarts | `lab cluster` |
| `toomanyrequests` / ErrImagePull from docker.io | Docker Hub anonymous pull limit | Use the pre-pulled images (`podman images`), run `lab images`, or use the OCIR mirror |
| `kubectl top` says metrics not available | Metrics Server still starting | Wait 60 s; check `kubectl -n kube-system logs deploy/metrics-server` |
| `lab cluster` hangs at "Starting control-plane" | Memory, or SELinux denials | Check `free -g`; run `kind export logs ~/lab/work/kind-logs --name lab` and send it to the instructor |
| Remote Desktop shows a black screen | xrdp session problem | Disconnect and reconnect; if it stays black, ask the instructor |
