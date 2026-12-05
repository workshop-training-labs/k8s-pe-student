# M6 · Scheduling: affinity, topology spread, taints, DaemonSets and static Pods

Outline topics 2.4 to 2.7. You steer Pods onto (and away from) nodes and zones, dedicate a node with a taint, run an agent on every node, start a Pod with no API server involved, and watch a high-priority Pod push a low-priority one off a full node.

**Time:** about 1 hour 45 minutes.

Key terms: [GLOSSARY.md#m6](../GLOSSARY.md#m6)

**You need:** the kind cluster from M1 (its three workers carry zone labels `zone-a`, `zone-b`, `zone-c`). No catch-up script: this module uses only pre-pulled images.

## Before you start

**Starting state:** kind cluster `lab` with 4 Ready nodes.

```bash
lab status
kubectl get nodes -L topology.kubernetes.io/zone
cp -r ~/lab/course/m6 ~/lab/work/ && cd ~/lab/work/m6
```

**Expected:**

```
NAME                STATUS   ROLES           AGE     VERSION   ZONE
lab-control-plane   Ready    control-plane   4m11s   v1.36.4
lab-worker          Ready    <none>          4m2s    v1.36.4   zone-a
lab-worker2         Ready    <none>          4m2s    v1.36.4   zone-b
lab-worker3         Ready    <none>          4m2s    v1.36.4   zone-c
```

**Reading a scheduling failure.** Several steps below leave a Pod `Pending` on purpose. To see why, describe **one** Pending Pod (with `-l`, `kubectl describe` shows no events when it matches several Pods):

```bash
POD=$(kubectl get pods -l app=<name> --field-selector=status.phase=Pending -o name | head -1)
kubectl describe $POD | tail -1
```

Avoid `kubectl get events … | tail -1` here: events stay for an hour, so the last line may be from an earlier exercise.

**How the scheduler decides.** For every Pending Pod: **filter** the nodes that can't run it (resources, taints, node selectors, required affinity, spread constraints), then **score** the rest (preferred affinity, spreading, image locality, balance) and bind the Pod to the best one. Everything in this module is an input to one of those two steps.

## Exercise 1: Node selectors and node affinity (2.4)

**1.1 Required and preferred.**

```bash
cat 01-affinity.yaml
kubectl apply -f 01-affinity.yaml
kubectl get pods -l app=affine -o wide
```

**Expected:** all 4 Pods on `lab-worker2`:

```
affine-6cb54c99d8-2d7q8   1/1   Running   …   lab-worker2
affine-6cb54c99d8-4bmjd   1/1   Running   …   lab-worker2
affine-6cb54c99d8-n84d4   1/1   Running   …   lab-worker2
affine-6cb54c99d8-ws7jt   1/1   Running   …   lab-worker2
```

`lab-worker3` (zone-c) is filtered out by the **required** rule. Between `lab-worker` and `lab-worker2`, the **preferred** rule adds 80 points to zone-b, which outweighs the scheduler's wish to balance four tiny Pods. A preference is not a spread: if you want both zones used, that's topology spread (Exercise 3).

**1.2 Ask for something that doesn't exist.**

```bash
kubectl patch deploy affine --type=json -p '[{"op":"replace","path":"/spec/template/spec/affinity/nodeAffinity/requiredDuringSchedulingIgnoredDuringExecution/nodeSelectorTerms/0/matchExpressions/0/values","value":["zone-x"]}]'
kubectl get pods -l app=affine
POD=$(kubectl get pods -l app=affine --field-selector=status.phase=Pending -o name | head -1)
kubectl describe $POD | tail -1
```

**Expected:** two new Pods `Pending` and three old ones still `Running`: with 4 replicas, the default 25% `maxSurge` and `maxUnavailable` let the rollout add one and remove one, then it stops.

```
  Warning  FailedScheduling  5s    default-scheduler  0/4 nodes are available: 1 node(s) had untolerated taint(s), 3 node(s) didn't match Pod's node affinity/selector. no new claims to deallocate, preemption: 0/4 nodes are available: 4 Preemption is not helpful for scheduling.
```

Read it as the scheduler's filter report: every node is accounted for. The one with the taint is the control plane (Exercise 4.1). Kubernetes 1.36 no longer names the taint in this message.

**1.3 IgnoredDuringExecution.**

```bash
kubectl rollout undo deploy/affine && kubectl rollout status deploy/affine
kubectl label node lab-worker2 topology.kubernetes.io/zone=zone-x --overwrite
kubectl get pods -l app=affine -o wide          # nothing moves: still 4 on lab-worker2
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

**Expected:**

```
sidecache-848f654475-trpsf    Running   lab-worker
spread-hard-95b488494-25htx   Running   lab-worker
sidecache-848f654475-f5rtk    Running   lab-worker2
spread-hard-95b488494-6tr6g   Running   lab-worker2
sidecache-848f654475-7wvzd    Running   lab-worker3
spread-hard-95b488494-v8fb7   Running   lab-worker3
```

Three `spread-hard` Pods, one on each worker. Three `sidecache` Pods, one beside each `spread-hard` Pod (required affinity on `kubernetes.io/hostname`), spread out by their own preferred anti-affinity.

**2.2 Scale past the topology.**

```bash
kubectl scale deploy spread-hard --replicas=4
kubectl get pods -l app=spread-hard
POD=$(kubectl get pods -l app=spread-hard --field-selector=status.phase=Pending -o name | head -1)
kubectl describe $POD | tail -1
```

**Expected:** the fourth Pod stays `Pending`:

```
… 0/4 nodes are available: 1 node(s) had untolerated taint(s), 3 node(s) didn't match pod anti-affinity rules. … 3 No preemption victims found for incoming pod.
```
 A **required** anti-affinity on hostname caps replicas at the number of nodes. That is right for a quorum (etcd, ZooKeeper) and wrong for a stateless web tier, which is what topology spread is for.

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

**Expected:**

```
      2 lab-worker
      2 lab-worker2
      2 lab-worker3
…
      3 lab-worker
      2 lab-worker2
      2 lab-worker3
```

2/2/2 across the three workers, then 3/2/2 after scaling to 7: the skew between the fullest and emptiest zone never exceeds 1.

**3.1 Lose a zone.** Cordon a worker that has only 2 Pods (which worker got the 7th Pod depends on the scheduler, so pick it from the count above), then scale up:

```bash
NODE=$(kubectl get pods -l app=spread -o wide --no-headers | awk '{print $7}' | sort | uniq -c | sort -n | awk 'NR==1{print $2}')
echo $NODE
kubectl cordon $NODE
kubectl scale deploy spread --replicas=9
kubectl get pods -l app=spread -o wide | grep -c Pending
POD=$(kubectl get pods -l app=spread --field-selector=status.phase=Pending -o name | head -1)
kubectl describe $POD | tail -1
kubectl uncordon $NODE
kubectl get pods -l app=spread -o wide --no-headers | awk '{print $7}' | sort | uniq -c
```

**Expected:** one Pod stays `Pending` (the two open zones now have 3 each, the cordoned zone 2):

```
… 0/4 nodes are available: 1 node(s) had untolerated taint(s), 1 node(s) were unschedulable, 2 node(s) didn't match pod topology spread constraints. …
```

One more Pod in an open zone would make the skew 2, and the zone constraint is `DoNotSchedule`. After `uncordon` the Pending Pod lands on `$NODE` within seconds and the count is 3/3/3.

**Why it matters:** `DoNotSchedule` protects you against "everything ended up in one zone" but can block scaling during a zone outage; `ScheduleAnyway` keeps scaling and only prefers balance. On OKE the zone label is the availability or fault domain, so the same YAML spreads across real failure domains. `minDomains: 3` makes the scheduler count zones that have no Pod yet.

```bash
kubectl delete -f 03-spread.yaml
```

## Exercise 4: Taints and tolerations (2.5)

**4.1 What's already tainted.**

```bash
kubectl get nodes -o custom-columns=NAME:.metadata.name,TAINTS:.spec.taints
```

**Expected:**

```
NAME                TAINTS
lab-control-plane   [map[effect:NoSchedule key:node-role.kubernetes.io/control-plane]]
lab-worker          <none>
lab-worker2         <none>
lab-worker3         <none>
```

Only the control plane is tainted. That is why none of your Pods has ever landed there, and it's the "1 node(s) had untolerated taint(s)" in every scheduling message so far.

**4.2 Dedicate a node.**

```bash
kubectl taint node lab-worker3 dedicated=batch:NoSchedule
kubectl label node lab-worker3 dedicated=batch
kubectl create deployment plain --image=docker.io/library/nginx:stable --replicas=6
kubectl get pods -l app=plain -o wide --no-headers | awk '{print $7}' | sort | uniq -c
kubectl apply -f 04-dedicated.yaml
kubectl get pods -l app=batch -o wide
```

**Expected:** the 6 `plain` Pods use only `lab-worker` and `lab-worker2` (3 each). Both `batch` Pods run on `lab-worker3`.

A **taint** keeps everything off unless it tolerates it; a **toleration** only *allows* a Pod onto the node, it doesn't attract it. Dedicating a node needs both: the toleration and a selector or affinity for the node's label. That is how OKE GPU or ARM node pools are reserved.

**4.3 NoExecute: evict what's already running.**

```bash
kubectl get pods -o wide | grep lab-worker2 | head -3
kubectl taint node lab-worker2 maintenance=now:NoExecute
sleep 10; kubectl get pods -o wide | grep -c lab-worker2
kubectl get pods -A -o wide | grep lab-worker2
kubectl taint node lab-worker2 maintenance=now:NoExecute-
```

**Expected:** `0` of your Pods left on `lab-worker2` after 10 seconds (the `plain` Pods moved to `lab-worker`); only these remain:

```
kube-system   kindnet-kdb7m      1/1   Running   0   5m18s   10.89.0.18   lab-worker2
kube-system   kube-proxy-2c2dr   1/1   Running   0   5m18s   10.89.0.18   lab-worker2
```

kube-proxy and kindnet stay: their DaemonSets tolerate every taint (`operator: Exists`). The trailing `-` removes the taint.

**Why it matters:** the node lifecycle controller uses exactly this mechanism: a NotReady node gets `node.kubernetes.io/not-ready:NoExecute`, and every Pod has a default toleration of 300 s for it. That is the 5-minute eviction delay you saw in M1. The `jq` line shows the two defaults on a Pod you never gave tolerations:

```
{"effect":"NoExecute","key":"node.kubernetes.io/not-ready","operator":"Exists","tolerationSeconds":300}
{"effect":"NoExecute","key":"node.kubernetes.io/unreachable","operator":"Exists","tolerationSeconds":300}
```

```bash
kubectl get pod -l app=plain -o jsonpath='{.items[0].spec.tolerations}' | jq -c '.[]'
kubectl delete deploy plain
kubectl delete -f 04-dedicated.yaml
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

**Expected:**

```
NAME         DESIRED   CURRENT   READY   UP-TO-DATE   AVAILABLE   NODE SELECTOR   AGE
node-agent   4         4         4       4            4           <none>          1s
…
[pod/node-agent-kb6hc/agent] 16:00:53 agent v1 on lab-worker: 2.43 5.31 2.83 12/922 15
[pod/node-agent-n6xsl/agent] 16:00:53 agent v1 on lab-worker3: 2.43 5.31 2.83 4/942 14
[pod/node-agent-vlwq8/agent] 16:00:53 agent v1 on lab-worker2: 2.43 5.31 2.83 13/941 15
[pod/node-agent-xkdkb/agent] 16:00:53 agent v1 on lab-control-plane: 2.43 5.31 2.83 11/922 15
```

One Pod on each worker **and** on the control plane (the DaemonSet tolerates its taint). Each reads `/proc/loadavg` through a `hostPath` volume. On real nodes every line would differ; here all four are equal because kind nodes share your VM's kernel.

**5.1 A rolling update, one node at a time.**

```bash
kubectl set env ds/node-agent VERSION=v2
time kubectl rollout status ds/node-agent
kubectl rollout history ds/node-agent
kubectl logs -l app=node-agent --prefix --tail=1
```

**Expected:** the rollout takes about **2 minutes** (`real 2m3s` in our test), one node at a time (`maxUnavailable: 1`). Why so slow for four tiny Pods? The agent is `sh` running a loop as PID 1 without a SIGTERM handler: exactly the `deaf` Pod from M5. Each old Pod waits out the default 30-second grace period. Afterwards the log lines say `agent v2`.

**5.2 Only some nodes.**

```bash
kubectl label node lab-worker lab-worker2 agent=yes
kubectl patch ds node-agent -p '{"spec":{"template":{"spec":{"nodeSelector":{"agent":"yes"}}}}}'
kubectl rollout status ds/node-agent
kubectl get pods -l app=node-agent -o wide       # again after 30 s if some are still Terminating
```

**Expected:** after the rollout, only 2 agent Pods, on `lab-worker` and `lab-worker2`. The control-plane and `lab-worker3` Pods are removed, not moved; they show `Terminating` for up to 30 seconds first (the same SIGTERM story as 5.1).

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

**Expected:** `ls` prints nothing (no static Pods on a worker), then:

```
static-web-lab-worker2   1/1     Running   0          15s   10.244.2.25   lab-worker2
CONTAINER       IMAGE           CREATED          STATE     NAME    ATTEMPT   POD ID          POD
a4b61251783a0   77a4afeb99e02   15 seconds ago   Running   nginx   0         5b243bc8de6dc   static-web-lab-worker2
```

The node name is appended: this is the **mirror Pod**, a read-only copy the kubelet publishes so you can see it.

```bash
kubectl delete pod static-web-lab-worker2
sleep 5; kubectl get pods | grep static-web
podman exec lab-worker2 crictl ps --name nginx
podman exec lab-worker2 rm /etc/kubernetes/manifests/static-web.yaml
sleep 15; kubectl get pods | grep static-web; podman exec lab-worker2 crictl ps --name nginx
```

**Expected:** after `kubectl delete`, the mirror Pod comes straight back (briefly `0/1 Pending` while the kubelet republishes it), and `crictl ps` shows the same container ID `a4b61251783a0`, still running: the container never stopped. After `rm`, `grep` finds nothing and `crictl ps` lists no nginx container. Only removing the file stops it.

**Why it matters:** this is how kubeadm and kind run the API server, etcd, scheduler and controller manager. On OKE you never see them: the managed control plane is Oracle's.

## Exercise 7: Priority and preemption (2.4)

Fill `lab-worker3` with low-priority Pods, then ask for a high-priority one that doesn't fit.

```bash
CPU_M=$(kubectl get node lab-worker3 -o json | jq -r '.status.allocatable.cpu | if endswith("m") then rtrimstr("m")|tonumber else tonumber*1000 end')
echo "lab-worker3 allocatable CPU: ${CPU_M}m"
sed -e "s/LOW_CPU/$((CPU_M*40/100))m/" 07-priority.yaml > 07-priority.mine.yaml
sed -e "s/HIGH_CPU/$((CPU_M*50/100))m/" 07-high.yaml > 07-high.mine.yaml
grep cpu: 07-priority.mine.yaml 07-high.mine.yaml
kubectl apply -f 07-priority.mine.yaml && kubectl rollout status deploy/low
kubectl get pods -l app=low -o wide            # both low Pods Running on lab-worker3
kubectl apply -f 07-high.mine.yaml
kubectl get pod high -o wide -w                # Ctrl+C when Running (about 30 s)
kubectl get events --field-selector reason=Preempted --sort-by=.lastTimestamp | tail -2
kubectl get pods -l app=low -o wide
```

Apply `high` only after both `low` Pods run: if everything arrives together, `high` simply takes the free space first and there is nothing to preempt.

**Expected:** `4000m` allocatable, `1600m` per `low` Pod (80% together) and `2000m` for `high`. `high` can't fit, so the scheduler preempts one `low` Pod:

```
LAST SEEN   TYPE     REASON      OBJECT                     MESSAGE
20s         Normal   Preempted   pod/low-779f459969-2l4kc   Preempted by pod 373685ce-… on node lab-worker3
```

`high` stays `Pending` for about 30 seconds: preemption is a graceful eviction, and `sleep` as PID 1 ignores SIGTERM (M5), so the victim gets its full grace period. Then `high` runs. The evicted `low` Pod's replacement stays `Pending`: there's no room left for it.

**Why it matters:** requests, not actual use, decide what fits (M3). Priority decides who gives way when the cluster is full. Kubernetes' own components run with `system-cluster-critical` and `system-node-critical` so your workloads can never preempt them.

```bash
kubectl delete -f 07-high.mine.yaml -f 07-priority.mine.yaml
```

## Break-fix challenge

Run this, then get the Deployment to 3 running Pods **without changing the Deployment**.

```bash
kubectl taint node lab-worker lab-worker2 lab-worker3 tier=frontend:NoSchedule
kubectl create deployment stuck --image=docker.io/library/nginx:stable --replicas=3
kubectl get pods -l app=stuck
```

<details><summary>Hint, then the fix</summary>

Describe one of the Pending Pods (see "Reading a scheduling failure"): `0/4 nodes are available: 4 node(s) had untolerated taint(s).` The message doesn't say which taint, so list them: `kubectl get nodes -o custom-columns=NAME:.metadata.name,TAINTS:.spec.taints` shows `tier=frontend:NoSchedule` on every worker. Every schedulable node carries a taint the Pod doesn't tolerate. Remove it from the workers: `kubectl taint node lab-worker lab-worker2 lab-worker3 tier=frontend:NoSchedule-`. The Pending Pods schedule at once (the Deployment was Ready 1 second later in our test), no restart needed. (Changing the Deployment would also work: add a toleration.)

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

**Expected:** only the control plane has a taint, no node is unschedulable (`UNSCHED <none>`), zones are back to a/b/c and the `DEDICATED` and `AGENT` columns are empty.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Pod `Pending`, event lists taints | a taint from an earlier step is still on a worker | `kubectl get nodes -o custom-columns=NAME:.metadata.name,TAINTS:.spec.taints`; remove with `<key>-` |
| Pods all on one worker in Ex 3 | a worker is still cordoned | `kubectl uncordon lab-worker3` |
| `lab-worker2` lost its zone label | 1.3 relabel not undone | `kubectl label node lab-worker2 topology.kubernetes.io/zone=zone-b --overwrite` |
| `static-web` never appears | file copied to the wrong node or path, or YAML error | `podman exec lab-worker2 ls /etc/kubernetes/manifests`; `podman exec lab-worker2 journalctl -u kubelet --since -2min \| grep static` |
| `high` Running at once, one `low` Pod Pending, no `Preempted` event | `high` was applied together with `low`, so it took the free space first | delete both files' objects, then apply `07-priority.mine.yaml`, wait, then `07-high.mine.yaml` |
| `high` stays Pending for half a minute | normal: the preempted `low` Pod gets its 30 s grace period | wait |
| apply fails with `quantities must match the regular expression` | the sed step was skipped, so the request is literally `LOW_CPU` or `HIGH_CPU` | recreate the `.mine.yaml` files as in Ex 7 |
| `kubectl describe pod -l …` shows no Events | `describe` with a selector that matches several Pods omits events | describe one Pod: see "Reading a scheduling failure" |
| DaemonSet update takes 2 minutes | the agent ignores SIGTERM; each Pod waits 30 s | expected (M5); a real agent handles SIGTERM |
| DaemonSet shows 3 of 3, not 4 | the control-plane toleration was removed | `kubectl apply -f 05-daemonset.yaml` |
