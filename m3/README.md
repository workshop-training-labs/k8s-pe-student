# M3 · Probes, requests and limits, QoS, namespaces and quotas

Outline topics 1.10 to 1.12. You give the web app the three probes and watch what each one does (and what it costs when it's wrong). Then you set requests and limits, see how the scheduler and the kernel enforce them, and turn a namespace into a team's space with a quota and defaults.

**Time:** about 2 hours (Exercise 1: 50 min, Exercise 2: 35 min, Exercise 3: 20 min, break-fix: 15 min).

Key terms: [GLOSSARY.md#m3](../GLOSSARY.md#m3)

**You need:** M2 done (the image `localhost/web:1.0` in kind). Everything runs on kind.

## Before you start

**Starting state:** your kind cluster `lab` with Metrics Server (M1) and `localhost/web:1.0` loaded (M2). Nothing else from M2 is needed: this module creates its own Redis and web tier.

```bash
lab status                         # cluster 'lab' with 4 of 4 nodes Ready?
lab update                         # the app gained the M3 teaching hooks on 3 Dec
lab start m3                       # only if you're behind, or your web image predates 3 Dec
cp -r ~/lab/course/m3 ~/lab/work/ && cd ~/lab/work/m3
```

**Expected** (`lab start m3`, when everything is already there):

```
Bringing your lab to the start of m3 (safe to run more than once)...
  - Metrics Server already installed
  - localhost/web:1.0 already in kind
Catch-up finished: kind-lab, 4 nodes Ready.
Ready for m3.
```

**The app's teaching hooks.** The web app has four switches, used only in this module. Each one affects a single Pod:

| Hook | What it does |
|---|---|
| `STARTUP_DELAY=<s>` (env) | the process waits that long before it opens port 8080, like an app loading data |
| `POST /chaos/liveness` | `/healthz` returns 500 from then on, like a stuck process |
| `POST /chaos/alloc?mb=N` | the app allocates and holds N MiB more memory |
| `POST /chaos/burn?seconds=N` | one thread keeps a CPU busy for N seconds |

## Exercise 1: Probes (1.10)

**1.1 A namespace for this module, and Redis.**

```bash
kubectl create namespace m3
kubectl config set-context --current --namespace=m3
kubectl config view --minify -o jsonpath='{..namespace}'; echo
kubectl create secret generic redis-auth --from-literal=REDIS_PASSWORD="$(openssl rand -hex 12)"
kubectl apply -f 01-redis.yaml
kubectl rollout status deploy/redis
```

**Expected:** `m3`, then `deployment "redis" successfully rolled out`. Your prompt now shows `(kind-lab:m3)`. Every command without `-n` goes to `m3`, and a clean-up is one `kubectl delete namespace`.

**1.2 No probes: Running is not ready.** The app takes 8 seconds to open its port.

```bash
kubectl apply -f 02-web.yaml
kubectl get pods -l app=web -w            # Ctrl+C after a few seconds
```

**Expected:** all three Pods show `1/1 Running` about 1 second after they're created, although none of them is listening yet:

```
web-d496748d8-bq9lh   1/1     Running             0          1s
web-d496748d8-f45gh   1/1     Running             0          1s
web-d496748d8-5xds7   1/1     Running             0          1s
```

Without a readiness probe, Kubernetes knows only that the process started, so the Pod counts as ready and gets traffic immediately. Now restart the Deployment while you send two requests a second for 20 seconds:

```bash
kubectl rollout restart deployment/web
for i in $(seq 40); do curl -s -o /dev/null -w '%{http_code}\n' --max-time 1 localhost:30080/healthz; sleep 0.5; done | sort | uniq -c
```

**Expected** (the numbers vary by a few):

```
     12 000
     28 200
```

`000` means no HTTP answer: the request went to a new Pod that wasn't listening yet. About a third of the requests failed during an ordinary restart.

**1.3 Readiness: "may I get traffic?"** First see what changes, then apply it and repeat the test:

```bash
kubectl diff -f 03-web-readiness.yaml
kubectl apply -f 03-web-readiness.yaml
kubectl rollout status deployment/web
kubectl rollout restart deployment/web
for i in $(seq 40); do curl -s -o /dev/null -w '%{http_code}\n' --max-time 1 localhost:30080/healthz; sleep 0.5; done | sort | uniq -c
```

**Expected:** `kubectl diff` shows the new `readinessProbe` block (plus defaults it fills in: `timeoutSeconds: 1`, `successThreshold: 1`, `scheme: HTTP`). After the restart:

```
      1 000
     39 200
```

New Pods get traffic only after `/readyz` answers 200, and the rollout waits for each new Pod to be ready before it removes an old one. The failures that remain (0 to 2) come from the other end: a Pod that is shutting down is still in the Service for a moment. M5 fixes that with graceful shutdown and `preStop`.

**What does `/readyz` check?** The app's own port and Redis. Find out what that costs:

```bash
kubectl scale deployment/redis --replicas=0
sleep 10; kubectl get pods -l app=web
kubectl get endpointslices -l kubernetes.io/service-name=web-nodeport \
  -o jsonpath='{range .items[*].endpoints[*]}{.addresses[0]}  ready={.conditions.ready}{"\n"}{end}'
curl -s -m 2 -o /dev/null -w 'nodeport: %{http_code}\n' localhost:30080/healthz
kubectl get events --field-selector reason=Unhealthy --sort-by=.lastTimestamp | tail -2
kubectl scale deployment/redis --replicas=1
```

**Expected:** all three web Pods are `0/1 Running` with **0 restarts**, every endpoint shows `ready=false`, and the NodePort answers `000`. The events say `Readiness probe failed: ... /readyz: context deadline exceeded` (or `statuscode: 503`). About 10 seconds after Redis is back, the Pods are `1/1` again.

**Why it matters:** readiness never restarts anything; it only takes a Pod out of the Service. A readiness check on a **shared** dependency takes **every** Pod out at once, so a Redis blip becomes a full outage, even for pages that don't need Redis. Check your own process in readiness, or degrade gracefully (this app still serves pages without Redis). Check a dependency only when a Pod really can't do anything useful without it.

**1.4 Liveness: "should I be restarted?"**

```bash
kubectl apply -f 04-web-liveness.yaml
kubectl rollout status deployment/web
kubectl get pods -l app=web                    # wait until exactly 3 Pods are listed
curl -s -X POST localhost:30080/chaos/liveness; echo
kubectl get pods -l app=web -w                 # Ctrl+C when RESTARTS shows 1
kubectl get events --field-selector reason=Killing --sort-by=.lastTimestamp | tail -1
```

**Expected:** the POST answers `{"healthz":500,"pod":"web-..."}`, naming the Pod you broke. About 15 seconds later (3 failures × 5 seconds), that Pod shows `RESTARTS 1 (Xs ago)`. The event reads:

```
Normal   Killing   pod/web-d48ddcb8b-l9wn6   Container web failed liveness probe, will be restarted
```

The restart is a new container in the **same** Pod: same name, same IP, and a fresh process whose `/healthz` is healthy again. `kubectl logs <pod> --previous` shows the old container's last lines.

`/healthz` deliberately ignores Redis. If it checked Redis, a Redis outage would make the kubelet restart every web container again and again, which doesn't fix Redis and makes the recovery slower.

**1.5 A slow start meets liveness.** The new version needs 45 seconds to start, but liveness allows only about 15:

```bash
kubectl apply -f 05-web-slow.yaml
sleep 75; kubectl get pods -l app=web
kubectl get events --field-selector reason=Killing --sort-by=.lastTimestamp | tail -2
```

**Expected:** the new Pod shows `0/1 Running` with `RESTARTS 1` or more, and `Container web failed liveness probe, will be restarted`. It's killed every time before it finishes starting, so it never will. The three old Pods are still `1/1` and still serving: the rolling update waits for a ready new Pod, and that never comes. `kubectl rollout status` would wait forever (Ctrl+C).

The tempting fix is `initialDelaySeconds: 60` on liveness. It works, but it also means a Pod that hangs in its first minute is never restarted, and it's a guess you must update whenever start-up time changes.

**1.6 The right fix: a startup probe.**

```bash
kubectl diff -f 06-web-startup.yaml
kubectl apply -f 06-web-startup.yaml
time kubectl rollout status deployment/web --timeout=300s
kubectl get events --field-selector reason=Unhealthy --sort-by=.lastTimestamp | grep -i startup | tail -2
```

**Expected:** the rollout completes in about 2.5 minutes (three Pods one after the other, about 45 seconds each), with no restarts. The events show `Startup probe failed: ... connection refused` while each Pod starts. That's expected: the startup probe allows 45 × 2 s = 90 s. After its first success, liveness takes over with its short, strict timeout.

| Probe | Question | On failure | Typical check |
|---|---|---|---|
| startup | finished starting? | keep waiting, up to `failureThreshold × periodSeconds`, then restart | same endpoint as liveness |
| readiness | send me traffic? | removed from Service endpoints; **no restart** | can **this** Pod serve requests now? |
| liveness | still alive? | container **restarted** | is the process stuck? Never a dependency |

Probes can also be `exec` (run a command in the container), `tcpSocket` (is the port open?) or `grpc`. Every probe has a `timeoutSeconds` (default 1): a slow answer is a failure too. You'll see why that matters in Exercise 2.4.

## Exercise 2: Requests, limits and QoS (1.11)

**2.1 What a node offers.**

```bash
kubectl describe node lab-worker | sed -n '/^Allocatable/,/^System Info/p'
kubectl describe node lab-worker | sed -n '/Allocated resources/,/Events/p'
```

**Expected:** `cpu: 4` and about 31 GiB of memory: each kind node reports the whole VM, because all four nodes are containers on it. Allocated: a few hundred millicores of requests, limits `0`. The scheduler only adds up **requests**; it never looks at actual usage.

**2.2 Three QoS classes.**

```bash
kubectl apply -f 07-qos.yaml
kubectl wait --for=condition=Ready pod -l app=qos
kubectl get pods -l app=qos -o custom-columns=NAME:.metadata.name,QOS:.status.qosClass
for p in qos-guaranteed qos-burstable qos-besteffort; do echo "$p oom_score_adj=$(kubectl exec $p -- cat /proc/1/oom_score_adj)"; done
kubectl exec qos-guaranteed -- cat /sys/fs/cgroup/memory.max /sys/fs/cgroup/cpu.max
kubectl exec qos-besteffort -- cat /sys/fs/cgroup/memory.max /sys/fs/cgroup/cpu.max
```

**Expected:**

```
NAME             QOS
qos-besteffort   BestEffort
qos-burstable    Burstable
qos-guaranteed   Guaranteed
qos-guaranteed oom_score_adj=0
qos-burstable oom_score_adj=998
qos-besteffort oom_score_adj=1000
134217728
25000 100000
max
max 100000
```

You never set the QoS class: Kubernetes derives it from requests and limits, and the kubelet turns them into cgroup settings. The 128Mi memory limit becomes `memory.max` 134217728 bytes, and the 250m CPU limit becomes 25 ms of CPU per 100 ms period. BestEffort gets `max` for both.

`oom_score_adj` decides who the kernel kills first when a **node** runs out of memory: 1000 is first. On a real node a Guaranteed Pod gets **-997** (almost never killed). In kind on rootless Podman the nodes can't set scores below 0, so you see 0 here. Burstable is `1000 - 1000 × request / node memory`, which is 998 for a small request on a 31 GiB node.

**2.3 A memory limit: OOMKilled.**

```bash
kubectl apply -f 08-memory.yaml
kubectl wait --for=condition=Ready pod/mem-demo
kubectl port-forward pod/mem-demo 8081:8080 >/dev/null 2>&1 &
sleep 2
kubectl exec mem-demo -- cat /sys/fs/cgroup/memory.current
curl -s -X POST 'localhost:8081/chaos/alloc?mb=50'; echo
kubectl exec mem-demo -- cat /sys/fs/cgroup/memory.current
curl -s -m 5 -X POST 'localhost:8081/chaos/alloc?mb=80'; echo
kill %1
kubectl get pod mem-demo
kubectl describe pod mem-demo | grep -A4 'Last State'
```

**Expected:** about 40 MB in use at first, about 95 MB after holding 50 MiB more. The next 80 MiB would pass the 160Mi limit, so the second curl gets no answer. The Pod shows `RESTARTS 1`, and:

```
    Last State:     Terminated
      Reason:       OOMKilled
      Exit Code:    137
```

The kernel killed the process (137 = 128 + signal 9) and the kubelet restarted it, empty. There is **no event** for an OOM kill: you find it only in `Last State` (or `kubectl get pod -o yaml`). Memory can't be throttled, only refused, so going over a memory limit always ends in a kill.

**2.4 A CPU limit: throttled, not killed.**

```bash
kubectl apply -f 09-cpu.yaml
kubectl wait --for=condition=Ready pod/cpu-demo
kubectl port-forward pod/cpu-demo 8082:8080 >/dev/null 2>&1 &
sleep 2
kubectl exec cpu-demo -- grep -E 'nr_periods|nr_throttled' /sys/fs/cgroup/cpu.stat
curl -s -X POST 'localhost:8082/chaos/burn?seconds=120'; echo
sleep 40
kubectl top pod cpu-demo
kubectl exec cpu-demo -- grep -E 'nr_periods|nr_throttled' /sys/fs/cgroup/cpu.stat
time curl -s localhost:8082/healthz; echo
kill %1
```

**Expected:** the app asks for a whole CPU but `kubectl top` shows about `165m` to `200m`, never more than the 200m limit. `nr_throttled` jumps (for example from 31 to 292 of 449 periods), and `/healthz` takes about 250 ms instead of a few ms. The Pod is never killed; it's just slow.

Two lessons from one experiment. A CPU limit also slows **start-up** (the counter was already high before you burned anything). And slow answers can make a probe with `timeoutSeconds: 1` fail, so a CPU-starved Pod can be restarted for being "dead". Many platform teams set CPU **requests** but no CPU **limits** for that reason, and always set memory limits.

**2.5 A request no node can meet.**

```bash
kubectl apply -f 10-too-big.yaml
kubectl get pod too-big
kubectl get events --field-selector involvedObject.name=too-big \
  -o custom-columns=REASON:.reason,FROM:.reportingComponent,MESSAGE:.message
```

**Expected:** `Pending`, and:

```
FailedScheduling   default-scheduler   0/4 nodes are available: 1 node(s) had untolerated taint(s), 3 Insufficient cpu. ...
```

The scheduler compares the 6-CPU **request** with each node's allocatable 4 CPUs minus what's already requested. It doesn't matter that the nodes are idle. (Use `reportingComponent`: scheduler events leave the older `source.component` field empty.)

```bash
kubectl delete pod too-big qos-guaranteed qos-burstable qos-besteffort mem-demo cpu-demo
```

## Exercise 3: Namespaces, quotas and defaults (1.12)

**3.1 A team namespace with guard rails.**

```bash
kubectl apply -f 11-team-a.yaml
kubectl describe resourcequota -n team-a
kubectl describe limitrange -n team-a
```

**Expected:** a quota with every `Used` at 0 (`pods 6`, `requests.cpu 1`, `limits.memory 2Gi`, `services.nodeports 0` ...) and a LimitRange: default request `100m`/`96Mi`, default limit `250m`/`192Mi`, max `1`/`512Mi`.

**3.2 Defaults filled in.** `12-team-a-web.yaml` has no `resources` section at all:

```bash
kubectl apply -f 12-team-a-web.yaml
kubectl -n team-a rollout status deploy/web
kubectl -n team-a get pod -l app=web -o jsonpath='{.items[0].spec.containers[0].resources}'; echo
kubectl -n team-a describe resourcequota team-a-quota | tail -7
```

**Expected:** `{"limits":{"cpu":"250m","memory":"192Mi"},"requests":{"cpu":"100m","memory":"96Mi"}}`. The LimitRange admission plugin wrote them into the Pod when it was created. The quota shows `pods 2/6`, `requests.cpu 200m/1`.

**3.3 Hit the quota.**

```bash
kubectl -n team-a scale deploy/web --replicas=8
sleep 5
kubectl -n team-a get deploy,rs
kubectl -n team-a get events --field-selector reason=FailedCreate -o custom-columns=OBJECT:.involvedObject.name,MESSAGE:.message | tail -1
```

**Expected:** the Deployment says `6/8` and the ReplicaSet `DESIRED 8, CURRENT 6`, with:

```
web-756c8c4496   Error creating: pods "web-756c8c4496-2kxg8" is forbidden: exceeded quota: team-a-quota, requested: pods=1, used: pods=6, limited: pods=6
```

**Where to look:** the Deployment itself shows no error. The ReplicaSet's events have it, because the ReplicaSet creates the Pods. Admission errors land on whoever made the API call.

```bash
kubectl -n team-a create service nodeport web --tcp=80:8080
kubectl -n team-a run big --image=localhost/web:1.0 \
  --overrides='{"spec":{"containers":[{"name":"big","image":"localhost/web:1.0","resources":{"limits":{"memory":"1Gi"}}}]}}'
```

**Expected:** both refused, for different reasons: `exceeded quota: team-a-quota, requested: services.nodeports=1, ... limited: services.nodeports=0` and `maximum memory usage per Container is 512Mi, but limit is 1Gi` (the LimitRange's `max`).

**3.4 Namespaces are not walls.** Scale back, wait until only 2 Pods are left (Pods that are still terminating count against the quota), then call the `m3` app from `team-a`:

```bash
kubectl -n team-a scale deploy/web --replicas=2
kubectl -n team-a get pods                 # wait until 2 are listed
kubectl -n team-a run probe -q --rm -i --restart=Never --image=docker.io/curlimages/curl:latest -- \
  curl -s -m 3 web-nodeport.m3.svc.cluster.local/healthz; echo
```

**Expected:** `{"status":"ok"}`. A namespace scopes **names**, quotas, defaults and RBAC, but by default the network is flat: any Pod reaches any Service as `<service>.<namespace>.svc.cluster.local`. NetworkPolicy (M12) adds walls.

| Object | Scope | What it does |
|---|---|---|
| ResourceQuota | namespace total | caps the sum of requests/limits, object counts (pods, services, NodePorts, PVCs ...) |
| LimitRange | each container/Pod | fills in missing requests/limits, enforces min/max per container |
| PriorityClass | cluster | who gets scheduled (and preempts) first: M6 |

A quota on `requests.memory` with **no** LimitRange makes every Pod without a memory request fail with `must specify requests.memory`. That's one reason quotas and LimitRanges usually come together.

## Break-fix challenge (15 minutes)

```bash
kubectl apply -f 90-breakfix.yaml
```

The `shop` team says: *"Our app is deployed but nobody can reach it."* Find every reason, using only `kubectl get`, `describe`, `get events` and `logs` in namespace `shop`. There are **three**. Fix them with `kubectl patch` or `kubectl edit`, without deleting the namespace, until `shop` shows `3/3`. Then prove it answers:

```bash
kubectl -n shop port-forward svc/shop 8083:80 >/dev/null 2>&1 &
sleep 2; curl -s localhost:8083/api/info | jq -c '{title,pod}'; kill %1
```

<details>
<summary>Answer (try first)</summary>

What you should see after about 40 seconds:

```
deployment.apps/shop   0/3     2            0
replicaset.apps/shop-76cb95f5d8   3         2         0
pod/shop-76cb95f5d8-kxj28   0/1     OOMKilled   2 (36s ago)
```

1. **OOMKilled:** the 32Mi memory limit is below what the app needs to start (about 40 MB). `describe pod`: `Last State: Terminated, Reason: OOMKilled, Exit Code: 137`.
2. **Never ready:** the readiness probe checks port 8000; the app listens on 8080. Events: `Readiness probe failed: Get "http://10.244.x.x:8000/healthz": ... connection refused`. Even after the memory fix the Service would have no ready endpoints.
3. **Only 2 of 3 Pods:** the quota allows `pods: 2`. Events on the **ReplicaSet**: `exceeded quota: shop-quota, requested: pods=1, used: pods=2, limited: pods=2`.

The fix:

```bash
kubectl -n shop patch deployment shop --type=json -p '[
  {"op":"replace","path":"/spec/template/spec/containers/0/resources/limits/memory","value":"128Mi"},
  {"op":"replace","path":"/spec/template/spec/containers/0/resources/requests/memory","value":"96Mi"},
  {"op":"replace","path":"/spec/template/spec/containers/0/readinessProbe/httpGet/port","value":"http"}]'
kubectl -n shop patch resourcequota shop-quota --type=merge -p '{"spec":{"hard":{"pods":"4"}}}'
kubectl -n shop rollout status deploy/shop
```

The quota needs room for **4** Pods, not 3: during the rolling update the new ReplicaSet's surge Pod and the old ones exist at the same time. Alternatively, keep `pods: 2` and set `replicas: 2`, if that's what the team is allowed. The curl then prints `{"title":"Shop","pod":"shop-..."}`.

</details>

## Clean-up

```bash
kubectl delete namespace m3 team-a shop
kubectl config set-context --current --namespace=default
lab status
```

**Expected:** the three namespaces are gone in about 10 seconds (deleting a namespace deletes everything in it), and your prompt shows `(kind-lab:default)` again. `localhost/web:1.0` stays loaded in kind for later modules.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `kubectl run probe … --rm -i` prints nothing | the curl Pod finished before kubectl attached to it | run the same command again |
| `curl -X POST .../chaos/...` returns `{"detail":"Not Found"}` | your `localhost/web:1.0` was built before 3 Dec | `lab update`, then `lab start m3` (it rebuilds and reloads the image) |
| All web Pods `0/1`, 0 restarts | readiness fails: Redis down, or the `redis-auth` Secret is missing in `m3` | `kubectl get pods,secret`; `kubectl describe pod -l app=web \| grep -A2 Readiness`; redo 1.1 |
| `kubectl port-forward` stops at once, or curl gets `Connection refused` on 8081/8082 | the app wasn't listening yet; port-forward exits on the first refused connection | `kubectl wait --for=condition=Ready pod/<name>`, then start the port-forward again |
| `bind: address already in use` on 8081/8082 | a port-forward from an earlier try still runs | `jobs`, then `kill %1` (or `pkill -f 'port-forward'`) |
| `kubectl top` says `metrics not available yet` | new Pod, Metrics Server scrapes every 15 s | wait 30-60 s; `kubectl top nodes` should work (M1 Ex 6) |
| `kubectl rollout status` hangs after `05-web-slow.yaml` | that's the lesson: the new Pod never becomes ready | Ctrl+C and go on with 1.6 |
| Liveness restarts Pods right after an apply in 1.4 | Pods still starting when you sent the POST, or an old Pod received it | wait until exactly 3 Pods are `1/1`, then POST again |
| `kubectl run probe` says `AlreadyExists` | an earlier `probe` Pod was left behind | `kubectl -n team-a delete pod probe` |
| `kubectl run probe` is `forbidden: exceeded quota` | Pods from the scale-down still terminating | wait until `kubectl -n team-a get pods` lists 2 |
| Everything goes to the wrong namespace | the context's namespace is still `m3` (or `default`) | look at the prompt; `kubectl config set-context --current --namespace=<ns>` |
