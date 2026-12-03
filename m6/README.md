# M6 · Scheduling: affinity, topology spread, taints, DaemonSets and static Pods

Outline topics 2.4 to 2.7. You steer Pods onto (and away from) nodes and zones, dedicate a node with a taint, run an agent on every node, start a Pod with no API server involved, and watch a high-priority Pod push a low-priority one off a full node.

**Time:** about 1 hour 45 minutes.

**You need:** the kind cluster from M1 (its three workers carry zone labels `zone-a`, `zone-b`, `zone-c`). No catch-up script: this module uses only pre-pulled images.

> **DRAFT, not yet tested on a lab VM.** Blocks marked **Expected (draft)** describe what should happen; the test run replaces them with real output.

## Before you start

**Starting state:** kind cluster `lab` with 4 Ready nodes.

```bash
lab status
kubectl get nodes -L topology.kubernetes.io/zone
cp -r ~/lab/course/m6 ~/lab/work/ && cd ~/lab/work/m6
```

**Expected (draft):** `lab-worker` in `zone-a`, `lab-worker2` in `zone-b`, `lab-worker3` in `zone-c`, the control plane without a zone.

**How the scheduler decides.** For every Pending Pod: **filter** the nodes that can't run it (resources, taints, node selectors, required affinity, spread constraints), then **score** the rest (preferred affinity, spreading, image locality, balance) and bind the Pod to the best one. Everything in this module is an input to one of those two steps.

## Exercise 1: Node selectors and node affinity (2.4)

**1.1 Required and preferred.**

```bash
cat 01-affinity.yaml
kubectl apply -f 01-affinity.yaml
kubectl get pods -l app=affine -o wide
```

**Expected (draft):** all 4 Pods on `lab-worker` or `lab-worker2`, most of them on `lab-worker2` (zone-b, weight 80). None on `lab-worker3`: zone-c fails the **required** rule.

**1.2 Ask for something that doesn't exist.**

```bash
kubectl patch deploy affine --type=json -p '[{"op":"replace","path":"/spec/template/spec/affinity/nodeAffinity/requiredDuringSchedulingIgnoredDuringExecution/nodeSelectorTerms/0/matchExpressions/0/values","value":["zone-x"]}]'
kubectl get pods -l app=affine
kubectl describe pod -l app=affine | grep -A4 Events | tail -5
```

**Expected (draft):** two new Pods `Pending` and three old ones still Running: with 4 replicas, the default 25% `maxSurge` and `maxUnavailable` let the rollout add one and remove one, then it stops. The event reads `0/4 nodes are available: 1 node(s) had untolerated taint {node-role.kubernetes.io/control-plane: }, 3 node(s) didn't match Pod's node affinity/selector.` Read it as the scheduler's filter report: every node is accounted for.

**1.3 IgnoredDuringExecution.**

```bash
kubectl rollout undo deploy/affine && kubectl rollout status deploy/affine
kubectl label node lab-worker2 topology.kubernetes.io/zone=zone-x --overwrite
kubectl get pods -l app=affine -o wide          # nothing moves
kubectl label node lab-worker2 topology.kubernetes.io/zone=zone-b --overwrite
kubectl delete -f 01-affinity.yaml
```

**Why it matters:** affinity is checked only at scheduling time. Relabelling a node doesn't evict anything; a Pod that no longer "belongs" stays until something else (a rollout, a drain, the descheduler) moves it.

## Exercise 2: Pod affinity and anti-affinity (2.4)

**2.1 One per node, and a cache next to each.**

```bash
kubectl apply -f 02-anti-affinity.yaml
kubectl get pods -l 'app in (spread-hard,sidecache)' -o wide --sort-by=.spec.nodeName
```

**Expected (draft):** three `spread-hard` Pods, one on each worker. Three `sidecache` Pods, one beside each `spread-hard` Pod (required affinity on `kubernetes.io/hostname`), spread out by their own preferred anti-affinity.

**2.2 Scale past the topology.**

```bash
kubectl scale deploy spread-hard --replicas=4
kubectl get pods -l app=spread-hard
kubectl get events --field-selector reason=FailedScheduling --sort-by=.lastTimestamp | tail -1
```

**Expected (draft):** the fourth Pod stays `Pending`: `… 3 node(s) didn't match pod anti-affinity rules`. A **required** anti-affinity on hostname caps replicas at the number of nodes. That is right for a quorum (etcd, ZooKeeper) and wrong for a stateless web tier, which is what topology spread is for.

```bash
kubectl delete -f 02-anti-affinity.yaml
```

## Exercise 3: Topology spread constraints (2.4)

```bash
cat 03-spread.yaml
kubectl apply -f 03-spread.yaml && kubectl rollout status deploy/spread
kubectl get pods -l app=spread -o wide --no-headers | awk '{print $7}' | sort | uniq -c
kubectl scale deploy spread --replicas=7 && kubectl rollout status deploy/spread
kubectl get pods -l app=spread -o wide --no-headers | awk '{print $7}' | sort | uniq -c
```

**Expected (draft):** 2/2/2 across the three workers, then 3/2/2 after scaling: the skew between the fullest and emptiest zone never exceeds 1.

**3.1 Lose a zone.** Cordon zone-c and scale up:

```bash
kubectl cordon lab-worker3
kubectl scale deploy spread --replicas=9
kubectl get pods -l app=spread -o wide | grep -c Pending
kubectl uncordon lab-worker3
kubectl get pods -l app=spread -o wide --no-headers | awk '{print $7}' | sort | uniq -c
```

**Expected (draft):** while zone-c is cordoned, some new Pods stay `Pending`: placing them in zone-a/b would make the skew 2, and the zone constraint is `DoNotSchedule`. After `uncordon` they land on `lab-worker3` and the count is 3/3/3.

**Why it matters:** `DoNotSchedule` protects you against "everything ended up in one zone" but can block scaling during a zone outage; `ScheduleAnyway` keeps scaling and only prefers balance. On OKE the zone label is the availability or fault domain, so the same YAML spreads across real failure domains. `minDomains: 3` makes the scheduler count zones that have no Pod yet.

```bash
kubectl delete -f 03-spread.yaml
```

## Exercise 4: Taints and tolerations (2.5)

**4.1 What's already tainted.**

```bash
kubectl get nodes -o custom-columns=NAME:.metadata.name,TAINTS:.spec.taints
```

**Expected (draft):** only `lab-control-plane`, with `node-role.kubernetes.io/control-plane:NoSchedule`. That is why none of your Pods has ever landed there.

**4.2 Dedicate a node.**

```bash
kubectl taint node lab-worker3 dedicated=batch:NoSchedule
kubectl label node lab-worker3 dedicated=batch
kubectl create deployment plain --image=docker.io/library/nginx:stable --replicas=6
kubectl get pods -l app=plain -o wide --no-headers | awk '{print $7}' | sort | uniq -c
kubectl apply -f 04-dedicated.yaml
kubectl get pods -l app=batch -o wide
```

**Expected (draft):** the 6 `plain` Pods use only `lab-worker` and `lab-worker2`. Both `batch` Pods run on `lab-worker3`.

A **taint** keeps everything off unless it tolerates it; a **toleration** only *allows* a Pod onto the node, it doesn't attract it. Dedicating a node needs both: the toleration and a selector or affinity for the node's label. That is how OKE GPU or ARM node pools are reserved.

**4.3 NoExecute: evict what's already running.**

```bash
kubectl get pods -o wide | grep lab-worker2 | head -3
kubectl taint node lab-worker2 maintenance=now:NoExecute
sleep 10; kubectl get pods -o wide | grep -c lab-worker2
kubectl taint node lab-worker2 maintenance=now:NoExecute-
```

**Expected (draft):** within seconds, every Pod on `lab-worker2` that doesn't tolerate the taint is evicted (the `plain` Pods move to `lab-worker`); kube-proxy and kindnet stay: their DaemonSets tolerate every taint (`operator: Exists`). The trailing `-` removes the taint.

**Why it matters:** the node lifecycle controller uses exactly this mechanism: a NotReady node gets `node.kubernetes.io/not-ready:NoExecute`, and every Pod has a default toleration of 300 s for it. That is the 5-minute eviction delay you saw in M1.

```bash
kubectl get pod -l app=plain -o jsonpath='{.items[0].spec.tolerations}' | jq .
kubectl delete deploy plain -f 04-dedicated.yaml
kubectl taint node lab-worker3 dedicated=batch:NoSchedule-
kubectl label node lab-worker3 dedicated-
```

## Exercise 5: DaemonSets (2.6)

```bash
kubectl apply -f 05-daemonset.yaml
kubectl get ds node-agent
kubectl get pods -l app=node-agent -o wide
kubectl logs -l app=node-agent --prefix --tail=1
```

**Expected (draft):** `DESIRED 4 CURRENT 4 READY 4`: one Pod on each worker **and** on the control plane (the DaemonSet tolerates its taint). Each log line shows its node's name and load average read from the node's `/proc`.

**5.1 A rolling update, one node at a time.**

```bash
kubectl set env ds/node-agent VERSION=v2
kubectl rollout status ds/node-agent
kubectl rollout history ds/node-agent
```

**5.2 Only some nodes.**

```bash
kubectl label node lab-worker lab-worker2 agent=yes
kubectl patch ds node-agent -p '{"spec":{"template":{"spec":{"nodeSelector":{"agent":"yes"}}}}}'
kubectl get pods -l app=node-agent -o wide
```

**Expected (draft):** after the rollout, only 2 agent Pods, on `lab-worker` and `lab-worker2`.

**Why it matters:** log shippers (Fluent Bit, M17), CNI plugins (kindnet, flannel on OKE), kube-proxy, CSI node plugins and monitoring agents are DaemonSets. Their Pods are created by the DaemonSet controller with a node already chosen, then pass through the scheduler for the usual checks.

```bash
kubectl delete -f 05-daemonset.yaml
kubectl label node lab-worker lab-worker2 agent-
```

## Exercise 6: Static Pods (2.7)

A static Pod is a manifest file the **kubelet** runs on its own, without the API server. The control plane itself starts this way (M1).

```bash
podman exec lab-worker2 ls /etc/kubernetes/manifests          # empty on a worker
podman cp 06-static-pod.yaml lab-worker2:/etc/kubernetes/manifests/static-web.yaml
sleep 15; kubectl get pods -o wide | grep static-web
```

**Expected (draft):** `static-web-lab-worker2  1/1  Running` on `lab-worker2`. The node name is appended: this is the **mirror Pod**, a read-only copy the kubelet publishes so you can see it.

```bash
kubectl delete pod static-web-lab-worker2
sleep 5; kubectl get pods | grep static-web
podman exec lab-worker2 crictl ps --name nginx
podman exec lab-worker2 rm /etc/kubernetes/manifests/static-web.yaml
sleep 15; kubectl get pods | grep static-web; podman exec lab-worker2 crictl ps --name nginx
```

**Expected (draft):** after `kubectl delete`, the mirror Pod comes straight back and the container never stopped (`crictl ps` shows the same container ID). Only removing the file stops it.

**Why it matters:** this is how kubeadm and kind run the API server, etcd, scheduler and controller manager. On OKE you never see them: the managed control plane is Oracle's.

## Exercise 7: Priority and preemption (2.4)

Fill `lab-worker3` with low-priority Pods, then ask for a high-priority one that doesn't fit.

```bash
CPU_M=$(kubectl get node lab-worker3 -o json | jq -r '.status.allocatable.cpu | if endswith("m") then rtrimstr("m")|tonumber else tonumber*1000 end')
echo "lab-worker3 allocatable CPU: ${CPU_M}m"
sed -e "s/LOW_CPU/$((CPU_M*40/100))m/" -e "s/HIGH_CPU/$((CPU_M*50/100))m/" 07-priority.yaml > 07-priority.mine.yaml
grep cpu: 07-priority.mine.yaml
kubectl apply -f 07-priority.mine.yaml
kubectl get pods -l 'app in (low)' -o wide; kubectl get pod high -o wide -w     # Ctrl+C when Running
kubectl get events --field-selector reason=Preempted --sort-by=.lastTimestamp | tail -2
kubectl get pods -l app=low
```

**Expected (draft):** two `low` Pods take 80% of the node's CPU. `high` needs 50%, so it can't fit; the scheduler **preempts** one `low` Pod (event `Preempted by pod … on node lab-worker3`) and `high` starts. The evicted `low` Pod's replacement stays `Pending`: there's no room left for it.

**Why it matters:** requests, not actual use, decide what fits (M3). Priority decides who gives way when the cluster is full. Kubernetes' own components run with `system-cluster-critical` and `system-node-critical` so your workloads can never preempt them.

```bash
kubectl delete -f 07-priority.mine.yaml
```

## Break-fix challenge

Run this, then get the Deployment to 3 running Pods **without changing the Deployment**.

```bash
kubectl taint node lab-worker lab-worker2 lab-worker3 tier=frontend:NoSchedule
kubectl create deployment stuck --image=docker.io/library/nginx:stable --replicas=3
kubectl get pods -l app=stuck
```

<details><summary>Hint, then the fix</summary>

`kubectl describe pod -l app=stuck` says `0/4 nodes are available: 1 node(s) had untolerated taint {node-role.kubernetes.io/control-plane: }, 3 node(s) had untolerated taint {tier: frontend}`. Every schedulable node carries a taint the Pod doesn't tolerate. Remove it from the workers: `kubectl taint node lab-worker lab-worker2 lab-worker3 tier=frontend:NoSchedule-`. The Pending Pods schedule within seconds, no restart needed. (Changing the Deployment would also work: add a toleration.)

</details>

```bash
kubectl delete deploy stuck
```

## Clean-up

```bash
kubectl delete priorityclass lab-low lab-high --ignore-not-found
kubectl get nodes -o custom-columns=NAME:.metadata.name,TAINTS:.spec.taints,UNSCHED:.spec.unschedulable
kubectl get nodes -L topology.kubernetes.io/zone,dedicated,agent
```

**Expected (draft):** only the control plane has a taint, no node is unschedulable, zones are back to a/b/c and no `dedicated` or `agent` labels remain.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Pod `Pending`, event lists taints | a taint from an earlier step is still on a worker | `kubectl get nodes -o custom-columns=NAME:.metadata.name,TAINTS:.spec.taints`; remove with `<key>-` |
| Pods all on one worker in Ex 3 | a worker is still cordoned | `kubectl uncordon lab-worker3` |
| `lab-worker2` lost its zone label | 1.3 relabel not undone | `kubectl label node lab-worker2 topology.kubernetes.io/zone=zone-b --overwrite` |
| `static-web` never appears | file copied to the wrong node or path, or YAML error | `podman exec lab-worker2 ls /etc/kubernetes/manifests`; `podman exec lab-worker2 journalctl -u kubelet --since -2min \| grep static` |
| `high` stays Pending without preempting | the sed step was skipped, so requests are literally `LOW_CPU` (apply fails) or too small | recreate `07-priority.mine.yaml` as in Ex 7 |
| DaemonSet shows 3 of 3, not 4 | the control-plane toleration was removed | `kubectl apply -f 05-daemonset.yaml` |
