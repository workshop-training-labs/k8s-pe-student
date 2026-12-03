# M5 · Pod lifecycle, rollouts, disruption budgets and labels

Outline topics 2.1 to 2.3. You follow a Pod from Pending to Terminated, see why some Pods take 30 seconds to die, tune a rolling update until it drops zero requests, and drain a node without taking the app down.

**Time:** about 1 hour 45 minutes.

**You need:** the baseline from M1 and M2 (kind cluster, Metrics Server, `localhost/web:1.0` and `1.1` in kind).

> **DRAFT, not yet tested on a lab VM.** Blocks marked **Expected (draft)** describe what should happen; the test run replaces them with real output.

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

**Expected (draft):** three `web-…` Pods `1/1 Running` with `app=web,pod-template-hash=…,tier=frontend,track=stable`, and one `redis-…` Pod with `app=redis,tier=backend`.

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

**Expected (draft):** terminal A shows a fourth web Pod being created at once. The relabelled Pod keeps running with `app=debug`, but it is no longer in the Service's endpoints and no longer owned (`kubectl get $POD -o jsonpath='{.metadata.ownerReferences}'` is empty).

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

**Expected (draft):** `Running`, then `PodReadyToStartContainers=True`, `Initialized=True`, `Ready=True`, `ContainersReady=True`, `PodScheduled=True`. The phase is a summary; the conditions say which gate a stuck Pod is waiting at.

**2.2 A polite shutdown.** Use two terminals.

```bash
# terminal A
kubectl apply -f 02-shutdown.yaml
kubectl wait --for=condition=Ready pod/polite pod/deaf
kubectl logs -f polite
# terminal B
time kubectl delete pod polite
```

**Expected (draft):** terminal A prints `preStop hook`, about 2 seconds later `SIGTERM received, finishing work`, then `bye` 3 seconds after that. `time` reports about 6 seconds.

The order is fixed: the Pod is marked Terminating and removed from endpoints, the **preStop** hook runs, then the kubelet sends **SIGTERM**, and if the container is still running when `terminationGracePeriodSeconds` (counted from the start, preStop included) runs out, **SIGKILL**.

**2.3 A deaf shutdown.**

```bash
time kubectl delete pod deaf
```

**Expected (draft):** about 20 seconds, the full grace period. PID 1 in a container is special: signals whose default action is "terminate" are ignored unless PID 1 installed a handler, and `sh` running a loop didn't. The kubelet waits, then sends SIGKILL (exit code 137).

**Why it matters:** this is the most common reason for slow rollouts and slow node drains. Fixes: handle SIGTERM in the app (FastAPI/Uvicorn does), use `exec` in entrypoint scripts so the app becomes PID 1, or add `tini` as init.

**2.4 A crash loop.**

```bash
kubectl apply -f 03-crash.yaml
sleep 60; kubectl get pod crasher
kubectl get pod crasher -o jsonpath='{.status.containerStatuses[0].lastState.terminated}{"\n"}' | jq .
kubectl logs crasher --previous
kubectl get events --field-selector involvedObject.name=crasher --sort-by=.lastTimestamp | tail -4
```

**Expected (draft):** `STATUS CrashLoopBackOff`, `RESTARTS 3` or `4`. The last state shows `"exitCode": 3` and `"reason": "Error"`. `--previous` shows `config missing` from the container that already died. The events show `Back-off restarting failed container`.

The back-off doubles after every crash (10 s, 20 s, 40 s … up to 5 minutes) and resets after the container has run cleanly for 10 minutes. `CrashLoopBackOff` is not an error from Kubernetes: it's Kubernetes waiting before it tries your broken container again.

```bash
kubectl delete -f 03-crash.yaml -f 02-shutdown.yaml --ignore-not-found
```

## Exercise 3: Rollouts you can trust (2.2)

**3.1 Measure a rolling update.** Use two terminals. Terminal A sends 4 requests a second for 75 seconds and counts the answers.

```bash
# terminal A
for i in $(seq 300); do curl -s -o /dev/null -w '%{http_code}\n' --max-time 1 localhost:30080/api/info; sleep 0.25; done | sort | uniq -c
# terminal B (start it right after A)
kubectl set image deploy/web web=localhost/web:1.1
kubectl annotate deploy/web kubernetes.io/change-cause='web 1.1' --overwrite
kubectl get rs -l app=web -w            # Ctrl+C when the new RS shows 3 3 3
```

**Expected (draft):** terminal A ends with only `200` lines (about 300 of them, a few fewer if curl was slow). Terminal B shows the new ReplicaSet going 1, 2, 3 and the old one 3, 2, 1, 0, one Pod at a time: `maxSurge: 1`, `maxUnavailable: 0`.

Three settings make this a zero-error rollout: the **readiness probe** (no traffic until `/readyz` answers), **minReadySeconds** (a new Pod must stay Ready 5 s before the next step), and the **preStop sleep** (an old Pod keeps answering for 5 s while every node's kube-proxy removes it from the Service).

**3.2 Take the safety net away.** Remove the preStop hook and the readiness probe, then roll back to 1.0 and measure again.

```bash
kubectl patch deploy web --type=json -p '[
  {"op":"remove","path":"/spec/template/spec/containers/0/lifecycle"},
  {"op":"remove","path":"/spec/template/spec/containers/0/readinessProbe"}]'
kubectl rollout status deploy/web
# terminal A: the same curl loop again; terminal B, right after:
kubectl rollout restart deploy/web
```

**Expected (draft):** a handful of `000` (connection refused or timed out) or `502`-like failures among the `200`s. Each new Pod gets traffic as soon as its process starts, and each old Pod stops before every node has stopped sending to it.

```bash
kubectl apply -f 01-web.yaml          # put the safety net back (and image 1.0)
kubectl rollout status deploy/web
```

**3.3 Batch several changes into one rollout.**

```bash
kubectl rollout pause deploy/web
kubectl set image deploy/web web=localhost/web:1.1
kubectl set env deploy/web APP_TITLE="M5 paused and resumed"
kubectl get rs -l app=web                  # nothing new yet
kubectl rollout resume deploy/web
kubectl rollout status deploy/web
kubectl rollout history deploy/web
```

**Expected (draft):** while paused, no new ReplicaSet appears. After `resume`, exactly one new ReplicaSet carries both changes, and `history` gains one revision, not two.

**3.4 A rollout that gets stuck.**

```bash
kubectl set image deploy/web web=localhost/web:9.9
kubectl rollout status deploy/web          # waits up to progressDeadlineSeconds (60 s)
kubectl get deploy web -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}{"\n"}{end}'
kubectl rollout undo deploy/web
```

**Expected (draft):** after about a minute `rollout status` stops with `error: deployment "web" exceeded its progress deadline`. The conditions show `Progressing=False ProgressDeadlineExceeded` and `Available=True`: the three old Pods never stopped serving. Kubernetes does **not** roll back by itself; the condition is the signal your pipeline (or Argo CD on Day 5) acts on.

**3.5 Recreate, for comparison.**

```bash
kubectl patch deploy web -p '{"spec":{"strategy":{"type":"Recreate","rollingUpdate":null}}}'
kubectl set image deploy/web web=localhost/web:1.1
kubectl get pods -l app=web -w            # Ctrl+C when 3 new Pods are Running
```

**Expected (draft):** all three old Pods go Terminating first, there is a gap with no web Pod, then three new ones start. Recreate exists for apps that can't run two versions at once (a schema migration, a single-writer lock); everything else uses RollingUpdate.

```bash
kubectl apply -f 01-web.yaml && kubectl rollout status deploy/web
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

**Expected (draft):** the node goes `Ready,SchedulingDisabled`, every Pod on it (web, and maybe redis or Metrics Server) is evicted and recreated elsewhere. `--ignore-daemonsets` is needed because kindnet and kube-proxy run on every node and would only come back.

Nothing stopped `drain` from evicting two web Pods at once if both were on that node. That's what a PDB is for.

**4.2 With a PDB.**

```bash
kubectl apply -f 04-pdb.yaml
kubectl get pdb web
```

**Expected (draft):** `MIN AVAILABLE 2`, `ALLOWED DISRUPTIONS 1`.

```bash
kubectl drain lab-worker lab-worker2 --ignore-daemonsets --delete-emptydir-data
kubectl get pods -l app=web -o wide
kubectl uncordon lab-worker lab-worker2
```

**Expected (draft):** if several web Pods have to move, `drain` prints `Cannot evict pod as it would violate the pod's disruption budget` and retries every 5 seconds until the replacement is Ready, then continues. At no point are fewer than 2 web Pods available. All web Pods end up on `lab-worker3`.

**4.3 Spread them again.** Uncordoning doesn't move anything back:

```bash
kubectl rollout restart deploy/web && kubectl rollout status deploy/web
kubectl get pods -l app=web -o wide
```

**Why it matters:** PDBs only protect against **voluntary** disruptions: `kubectl drain`, the cluster autoscaler, OKE node pool upgrades and node cycling (M16). A node that crashes ignores them. Redis here has one replica and no PDB, so a drain takes it down: that's a design decision you make on purpose, not by accident.

## Break-fix challenge

Run this, then make `kubectl drain lab-worker3 --ignore-daemonsets --delete-emptydir-data --timeout=60s` succeed **without deleting the PDB**.

```bash
kubectl patch pdb web --type merge -p '{"spec":{"minAvailable":3}}'
```

<details><summary>Hint, then the fix</summary>

`kubectl get pdb web` shows `ALLOWED DISRUPTIONS 0`: with 3 replicas and `minAvailable: 3`, no voluntary eviction is ever allowed, so drain retries until its timeout. Either scale up so there is room (`kubectl scale deploy web --replicas=4`, wait until Ready, then drain), or relax the budget (`minAvailable: 2`, or `maxUnavailable: 1`, which stays correct when you scale). A PDB that allows zero disruptions blocks node upgrades on OKE too: the node pool upgrade waits, then gives up on that node.

</details>

## Clean-up

```bash
kubectl uncordon lab-worker lab-worker2 lab-worker3 2>/dev/null
kubectl delete -f 04-pdb.yaml -f 01-web.yaml --ignore-not-found
kubectl delete -f ~/lab/course/m2/04-redis.yaml --ignore-not-found
kubectl delete secret redis-auth --ignore-not-found
kubectl delete pod -l course=k8s-pe --ignore-not-found
kubectl get nodes                              # all Ready, none SchedulingDisabled
```

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| web Pods `0/1 Running`, never Ready | Redis or `redis-auth` missing: `/readyz` needs Redis | `kubectl get pods -l app=redis`; redo 1.1 |
| `ErrImagePull` for `localhost/web:1.1` | 1.1 not loaded into kind | `lab start m5` |
| curl loop shows only `000` | `web-nodeport` missing or another module's Service holds 30080 | `kubectl get svc -A \| grep 30080` |
| `kubectl delete pod deaf` returns at once with `--wait=false` habits | the Pod still terminates in the background | `kubectl get pod deaf -w` |
| `drain` says `cannot delete Pods not managed by ReplicationController…` | a bare Pod (from Ex 2) is still on the node | delete it, or add `--force` (it's gone for good) |
| A node stays `SchedulingDisabled` | drain was interrupted | `kubectl uncordon <node>` |
| `rollout status` waits forever | `progressDeadlineSeconds` removed by an edit | `kubectl apply -f 01-web.yaml` |
