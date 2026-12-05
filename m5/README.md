# M5 · Pod lifecycle, rollouts, disruption budgets and labels

Outline topics 2.1 to 2.3. You follow a Pod from Pending to Terminated, see why some Pods take 30 seconds to die, tune a rolling update until it drops zero requests, and drain a node without taking the app down.

**Time:** about 1 hour 45 minutes.

Key terms: [GLOSSARY.md#m5](../GLOSSARY.md#m5)

**You need:** the baseline from M1 and M2 (kind cluster, Metrics Server, `localhost/web:1.0` and `1.1` in kind).

## Before you start

**Starting state:** kind cluster `lab` with 4 Ready nodes and the web images loaded. Nothing from M2's two-tier app is needed: you create it again here.

```bash
lab status                         # 4 of 4 nodes Ready? If not: lab cluster
podman exec lab-worker crictl images | grep localhost/web     # 1.0 and 1.1? If not: lab start m5
cp -r ~/lab/course/m5 ~/lab/work/ && cd ~/lab/work/m5
```

## Exercise 1: Labels, selectors and the orphan trick (2.3)

**1.1 Create the app.** The same two tiers as M2, with the settings this module tunes.

```bash
kubectl create secret generic redis-auth --from-literal=REDIS_PASSWORD="$(openssl rand -hex 12)"
kubectl apply -f ~/lab/course/m2/04-redis.yaml
kubectl apply -f 01-web.yaml
kubectl rollout status deploy/web
kubectl get pods --show-labels
```

**Expected:** about 8 seconds for the rollout, then:

```
NAME                     READY   STATUS    RESTARTS   AGE   LABELS
redis-86d7c9c774-z2fjj   1/1     Running   0          9s    app=redis,pod-template-hash=86d7c9c774,tier=backend,topology.kubernetes.io/zone=zone-c
web-5ddccc47c4-m577w     1/1     Running   0          9s    app=web,pod-template-hash=5ddccc47c4,tier=frontend,topology.kubernetes.io/zone=zone-c,track=stable
web-5ddccc47c4-q6zwm     1/1     Running   0          9s    app=web,pod-template-hash=5ddccc47c4,tier=frontend,topology.kubernetes.io/zone=zone-b,track=stable
web-5ddccc47c4-w2m59     1/1     Running   0          9s    app=web,pod-template-hash=5ddccc47c4,tier=frontend,topology.kubernetes.io/zone=zone-a,track=stable
```

Three kinds of label: the ones you wrote in the template (`app`, `tier`, `track`), `pod-template-hash` added by the Deployment to tell its ReplicaSets apart, and `topology.kubernetes.io/zone`, which Kubernetes 1.36 copies from the node onto the Pod when the Pod is scheduled (the kind workers carry zone labels a, b and c; M6 uses them).

**1.2 Select by label.**

```bash
kubectl get pods -L tier,track                               # labels as columns
kubectl get pods -l 'tier in (frontend,backend)'
kubectl get pods -l 'app=web,track!=canary'
kubectl get pods --field-selector spec.nodeName=lab-worker   # fields are not labels
kubectl get nodes -L topology.kubernetes.io/zone
```

Labels are for **selecting**: Services, ReplicaSets, PDBs, NetworkPolicies and `kubectl` all find their objects by label. Annotations are for **describing** (change causes, tool settings) and can't be selected on. Field selectors work on a handful of built-in fields only.

**1.3 Take a Pod out of its ReplicaSet.** Use two terminals.

```bash
# terminal A
kubectl get pods -l app=web -L app -w
# terminal B
POD=$(kubectl get pod -l app=web -o name | head -1)
kubectl label $POD app=debug --overwrite
kubectl get pods -L app
kubectl get endpointslices -l kubernetes.io/service-name=web-nodeport -o jsonpath='{.items[0].endpoints[*].targetRef.name}{"\n"}'
```

**Expected:** terminal A shows a fourth web Pod within a second:

```
web-5ddccc47c4-6x9tt   0/1     Pending             0          0s    web
web-5ddccc47c4-6x9tt   0/1     ContainerCreating   0          0s    web
web-5ddccc47c4-6x9tt   1/1     Running             0          3s    web
```

The relabelled Pod keeps running with `APP debug`, but it's gone from the Service's endpoints (three names, none of them yours) and no longer owned: `kubectl get $POD -o jsonpath='{.metadata.ownerReferences}'` prints nothing.

**Why it matters:** this is how you quarantine a misbehaving Pod in production: it leaves the load balancer and the controller replaces it, while you keep the original for `exec`, logs and a heap dump. Delete it when you're done:

```bash
kubectl delete $POD
```

## Exercise 2: How a Pod starts, crashes and stops (2.1)

**2.1 Phases and conditions.**

```bash
POD=$(kubectl get pod -l app=web -o name | head -1)
kubectl get $POD -o jsonpath='{.status.phase}{"\n"}'
kubectl get $POD -o jsonpath='{range .status.conditions[*]}{.type}={.status}{"\n"}{end}'
```

**Expected:**

```
Running
PodReadyToStartContainers=True
Initialized=True
Ready=True
ContainersReady=True
PodScheduled=True
```

The phase is a summary; the conditions say which gate a stuck Pod is waiting at.

**2.2 A polite shutdown.** Use two terminals.

```bash
# terminal A
kubectl apply -f 02-shutdown.yaml
kubectl wait --for=condition=Ready pod/polite pod/deaf
kubectl logs -f polite
# terminal B
time kubectl delete pod polite
```

**Expected:** terminal A prints

```
14:59:26 started
14:59:27 preStop hook
14:59:30 SIGTERM received, finishing work
14:59:33 bye
```

and `time` in terminal B reports `real 0m6.9s`: 2 s of preStop, 3 s of work after SIGTERM, plus a second or two for the kubelet and the API.

The order is fixed: the Pod is marked Terminating and removed from endpoints, the **preStop** hook runs, then the kubelet sends **SIGTERM**, and if the container is still running when `terminationGracePeriodSeconds` (counted from the start, preStop included) runs out, **SIGKILL**.

**2.3 A deaf shutdown.**

```bash
time kubectl delete pod deaf
```

**Expected:** `real 0m21.1s`: the full 20-second grace period. PID 1 in a container is special: signals whose default action is "terminate" are ignored unless PID 1 installed a handler, and `sh` running a loop didn't. The kubelet waits, then sends SIGKILL (exit code 137).

**Why it matters:** this is the most common reason for slow rollouts and slow node drains. Fixes: handle SIGTERM in the app (FastAPI/Uvicorn does), use `exec` in entrypoint scripts so the app becomes PID 1, or add `tini` as init.

**2.4 A crash loop.**

```bash
kubectl apply -f 03-crash.yaml
sleep 60; kubectl get pod crasher
kubectl get pod crasher -o jsonpath='{.status.containerStatuses[0].lastState.terminated}{"\n"}' | jq .
kubectl logs crasher --previous
kubectl get events --field-selector involvedObject.name=crasher --sort-by=.lastTimestamp | tail -4
```

**Expected:**

```
NAME      READY   STATUS   RESTARTS      AGE
crasher   0/1     Error    3 (35s ago)   60s
{
  "containerID": "containerd://5608fbe6…",
  "exitCode": 3,
  "finishedAt": "2026-12-03T15:00:28Z",
  "reason": "Error",
  "startedAt": "2026-12-03T15:00:26Z"
}
15:05:26 starting
config missing
…  Warning   BackOff   pod/crasher   Back-off restarting failed container main in pod crasher_default(…)
```

`--previous` shows the output of the container that already died: `config missing` is the clue. On Kubernetes 1.36 the STATUS column mostly says `Error` (the last exit) and sometimes `Running` for its 2 seconds; older versions showed `CrashLoopBackOff` while waiting. Don't rely on the word: a RESTARTS count that keeps rising and the `BackOff` event are the signal.

The wait between restarts doubles after every crash (10 s, 20 s, 40 s … up to 5 minutes) and resets after the container has run cleanly for 10 minutes. A crash loop is not an error in Kubernetes: it's Kubernetes waiting before it tries your broken container again.

```bash
kubectl delete -f 03-crash.yaml -f 02-shutdown.yaml --ignore-not-found
```

## Exercise 3: Rollouts you can trust (2.2)

**3.1 Measure a rolling update.** The requests come from a client Pod inside the cluster, like real callers of a Service. (From the VM, `localhost:30080` goes through rootless Podman's port forwarder, which in our tests hid refused connections: the same rollout showed 0 errors from the VM and 30% failures inside the cluster.)

```bash
kubectl run load --image=docker.io/curlimages/curl:latest --image-pull-policy=IfNotPresent \
  --restart=Never --command -- sleep 3600
kubectl wait --for=condition=Ready pod/load
```

Use two terminals. Terminal A sends 4 requests a second for 75 seconds and counts the answers.

```bash
# terminal A
kubectl exec load -- sh -c 'for i in $(seq 300); do curl -s -o /dev/null -w "%{http_code}\n" --max-time 1 web-nodeport/api/info; sleep 0.25; done | sort | uniq -c'
# terminal B (start it right after A)
kubectl set image deploy/web web=localhost/web:1.1
kubectl annotate deploy/web kubernetes.io/change-cause='web 1.1' --overwrite
kubectl get rs -l app=web -w            # Ctrl+C when the new RS shows 3 3 3
```

**Expected:** terminal A ends with `300 200`. In terminal B the new ReplicaSet goes 1, 2, 3 while the old one goes 3, 2, 1, 0, one Pod at a time (`maxSurge: 1`, `maxUnavailable: 0`). The whole rollout takes about 21 seconds.

Three settings make this a zero-error rollout: the **readiness probe** (no traffic until `/readyz` answers), **minReadySeconds** (a new Pod must stay Ready 5 s before the next step), and the **preStop sleep** (an old Pod keeps answering for 5 s while every node's kube-proxy removes it from the Service).

**3.2 Take the safety net away.** Our app starts in under a second, which hides the problem. Real apps (a JVM, a service that loads a model or warms a cache) need several seconds before they listen. The app has a setting for that: `STARTUP_DELAY=8` makes it wait 8 seconds before opening its port. Then remove the preStop hook and the readiness probe:

```bash
kubectl set env deploy/web STARTUP_DELAY=8
kubectl patch deploy web --type=json -p '[
  {"op":"remove","path":"/spec/template/spec/containers/0/lifecycle"},
  {"op":"remove","path":"/spec/template/spec/containers/0/readinessProbe"}]'
kubectl rollout status deploy/web
# terminal A: the same loop again; terminal B, right after:
kubectl rollout restart deploy/web
```

**Expected:** about 1 request in 12 fails, and the rollout finishes fast (16 s):

```
     24 000
    276 200
```

`000` means curl got no HTTP answer: the connection was refused. Without a readiness probe a Pod counts as Ready the moment its container starts, so the Service sends it traffic for 8 seconds before it listens.

Now put the safety net back, keep the slow start, and measure once more:

```bash
kubectl apply -f 01-web.yaml          # probes and preStop are back (and image 1.0)
kubectl rollout status deploy/web
# terminal A: the loop; terminal B, right after:
kubectl rollout restart deploy/web
```

**Expected:** `300 200` again, and the rollout takes about 45 seconds instead of 16: each new Pod gets traffic only after 8 s of start-up, its readiness probe and 5 s of minReadySeconds. Zero errors cost you a slower rollout.

`kubectl apply` didn't remove `STARTUP_DELAY`, because the file never had it: apply only manages the fields that are in the file. Remove it by hand:

```bash
kubectl set env deploy/web STARTUP_DELAY-
kubectl rollout status deploy/web
```

**3.3 Batch several changes into one rollout.**

```bash
kubectl rollout pause deploy/web
kubectl set image deploy/web web=localhost/web:1.1
kubectl set env deploy/web APP_TITLE="M5 paused and resumed"
kubectl annotate deploy/web kubernetes.io/change-cause='web 1.1 + new title' --overwrite
kubectl get rs -l app=web                  # nothing new yet
kubectl rollout resume deploy/web
kubectl rollout status deploy/web
kubectl rollout history deploy/web
```

**Expected:** while paused, `get rs` shows no new ReplicaSet. (One of the oldest may disappear: `revisionHistoryLimit: 5` keeps only five old ones.) After `resume`, exactly one new ReplicaSet carries both changes, and `history` gains one revision, not two:

```
REVISION  CHANGE-CAUSE
…
4         web 1.1 + new title
```

`change-cause` is an annotation on the Deployment that is copied to each new ReplicaSet. If you change the Deployment without updating it, the new revision inherits the old text, so older rows may repeat `web 1.1`. Set it with every change (pipelines do this automatically).

**3.4 A rollout that gets stuck.**

```bash
kubectl set image deploy/web web=localhost/web:9.9
kubectl rollout status deploy/web          # waits up to progressDeadlineSeconds (60 s)
kubectl get deploy web -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}{"\n"}{end}'
kubectl rollout undo deploy/web
```

`undo` prints `Warning: resource deployments/web was previously managed with 'kubectl apply'. Rolling back will not update the kubectl.kubernetes.io/last-applied-configuration annotation…`. That's right: after an undo the cluster no longer matches your file, and the next `kubectl apply` compares against stale data. In production you roll back by applying the previous file (or reverting the Git commit, Day 5).

**Expected:** after 61 seconds:

```
error: deployment "web" exceeded its progress deadline
Available=True MinimumReplicasAvailable
Progressing=False ProgressDeadlineExceeded
```

`kubectl get pods -l app=web` shows the three old Pods `Running` and one new Pod in `ImagePullBackOff`: with `maxUnavailable: 0` the old Pods never stopped serving. Kubernetes does **not** roll back by itself; the condition is the signal your pipeline (or Argo CD on Day 5) acts on.

**3.5 Recreate, for comparison.**

```bash
kubectl patch deploy web -p '{"spec":{"strategy":{"type":"Recreate","rollingUpdate":null}}}'
kubectl set image deploy/web web=localhost/web:1.1
kubectl get pods -l app=web -w            # Ctrl+C when 3 new Pods are Running
kubectl exec load -- sh -c 'for i in $(seq 40); do curl -s -o /dev/null -w "%{http_code}\n" --max-time 1 web-nodeport/api/info; sleep 0.25; done | sort | uniq -c'
```

Run the last command quickly after `set image` (or in a second terminal).

**Expected:** all three old Pods go `Terminating` first, then three new ones go `Pending` and start together. During the gap the loop sees errors, for example `10 000` and `30 200`. Recreate exists for apps that can't run two versions at once (a schema migration, a single-writer lock); everything else uses RollingUpdate.

```bash
kubectl apply -f 01-web.yaml && kubectl rollout status deploy/web
kubectl delete pod load --now          # a bare Pod would block 'kubectl drain' in Exercise 4
```

## Exercise 4: Draining a node with a PodDisruptionBudget (2.2)

**4.1 Without a PDB.**

```bash
kubectl scale deploy web --replicas=3
kubectl get pods -l app=web -o wide
NODE=$(kubectl get pods -l app=web -o jsonpath='{.items[0].spec.nodeName}')
echo "draining $NODE"
kubectl drain $NODE --ignore-daemonsets --delete-emptydir-data
kubectl get pods -o wide
kubectl uncordon $NODE
```

**Expected** (node names vary):

```
node/lab-worker cordoned
Warning: ignoring DaemonSet-managed Pods: kube-system/kindnet-6tmhm, kube-system/kube-proxy-2thc4
evicting pod default/web-664464f59d-c9lp5
evicting pod default/redis-86d7c9c774-5mctm
pod/redis-86d7c9c774-5mctm evicted
pod/web-664464f59d-c9lp5 evicted
node/lab-worker drained
```

The node goes `Ready,SchedulingDisabled` (cordoned), every Pod on it is evicted and recreated on another node. It takes about 7 seconds. `--ignore-daemonsets` is needed because kindnet and kube-proxy run on every node and would only come back.

Look at where the web Pods are now: one node has two of them, because the replacement had to go somewhere. Draining that node would evict both at once and leave only one web Pod. That's what a PDB is for.

**4.2 With a PDB.**

```bash
kubectl apply -f 04-pdb.yaml
kubectl get pdb web
```

**Expected:**

```
NAME   MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS   AGE
web    2               N/A               1                     0s
```

Now drain the node that holds two web Pods:

```bash
kubectl get pods -l app=web -o wide
NODE=$(kubectl get pods -l app=web -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort | uniq -d)
echo "draining $NODE"
kubectl drain $NODE --ignore-daemonsets --delete-emptydir-data
kubectl get pods -l app=web -o wide
kubectl uncordon $NODE
```

**Expected:**

```
evicting pod default/web-699cb457fc-wlt4v
evicting pod default/web-699cb457fc-nqcx2
error when evicting pods/"web-699cb457fc-nqcx2" -n "default" (will retry after 5s): Cannot evict pod as it would violate the pod's disruption budget.
evicting pod default/web-699cb457fc-nqcx2
pod/web-699cb457fc-wlt4v evicted
pod/web-699cb457fc-nqcx2 evicted
node/lab-worker3 drained
```

The first eviction uses the one allowed disruption. The second is refused until the replacement is Ready, then `drain` retries and continues: about 12 seconds in total, and never fewer than 2 web Pods available.

**4.3 Spread them again.** Uncordoning doesn't move anything back:

```bash
kubectl rollout restart deploy/web && kubectl rollout status deploy/web
kubectl get pods -l app=web -o wide
```

`drain` empties nodes one after another, so draining two nodes that hold one web Pod each never triggers the PDB: by the time it reaches the second node, the first replacement is Ready.

**Why it matters:** PDBs only protect against **voluntary** disruptions: `kubectl drain`, the cluster autoscaler, OKE node pool upgrades and node cycling (M16). A node that crashes ignores them. Redis here has one replica and no PDB, so a drain takes it down: that's a design decision you make on purpose, not by accident.

## Break-fix challenge

Run this, then make `kubectl drain lab-worker3 --ignore-daemonsets --delete-emptydir-data --timeout=60s` succeed **without deleting the PDB**.

```bash
kubectl patch pdb web --type merge -p '{"spec":{"minAvailable":3}}'
```

**Expected** (the symptom):

```
error: unable to drain node "lab-worker3" due to error: error when evicting pods/"web-74fb4f5ddc-6fzhr" -n "default": global timeout reached: 1m0s, continuing command...
```

Uncordon the node (`kubectl uncordon lab-worker3`) before you try again.

<details><summary>Hint, then the fix</summary>

`kubectl get pdb web` shows `ALLOWED DISRUPTIONS 0`: with 3 replicas and `minAvailable: 3`, no voluntary eviction is ever allowed, so drain retries until its timeout. Either scale up so there is room (`kubectl scale deploy web --replicas=4`, wait until Ready, then drain), or relax the budget (`minAvailable: 2`, or `maxUnavailable: 1`, which stays correct when you scale; with it the drain finished in 7 seconds in our test). A PDB that allows zero disruptions blocks node upgrades on OKE too: the node pool upgrade waits, then gives up on that node.

</details>

## Clean-up

```bash
kubectl uncordon lab-worker lab-worker2 lab-worker3 2>/dev/null
kubectl delete -f 04-pdb.yaml -f 01-web.yaml --ignore-not-found
kubectl delete -f ~/lab/course/m2/04-redis.yaml --ignore-not-found
kubectl delete secret redis-auth --ignore-not-found
kubectl delete pod -l course=k8s-pe --ignore-not-found
kubectl delete pod load --ignore-not-found
kubectl get nodes                              # all Ready, none SchedulingDisabled
```

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| web Pods `0/1 Running`, never Ready | Redis or `redis-auth` missing: `/readyz` needs Redis | `kubectl get pods -l app=redis`; redo 1.1 |
| `ErrImagePull` for `localhost/web:1.1` | 1.1 not loaded into kind | `lab start m5` |
| curl loop shows only `000` | `web-nodeport` missing, or no web Pod Ready | `kubectl get svc web-nodeport; kubectl get pods -l app=web` |
| 3.2 shows no errors | the loop ran from the VM (`localhost:30080`), or the restart came after the loop ended | run the loop with `kubectl exec load`, and start the restart within a few seconds |
| `drain`: `cannot delete Pods that declare no controller … default/load` | the `load` Pod from Exercise 3 is still there | `kubectl delete pod load` |
| `kubectl delete pod deaf` returns at once with `--wait=false` habits | the Pod still terminates in the background | `kubectl get pod deaf -w` |
| `drain` says `cannot delete Pods not managed by ReplicationController…` | a bare Pod (from Ex 2) is still on the node | delete it, or add `--force` (it's gone for good) |
| A node stays `SchedulingDisabled` | drain was interrupted | `kubectl uncordon <node>` |
| `rollout status` waits forever | `progressDeadlineSeconds` removed by an edit | `kubectl apply -f 01-web.yaml` |
