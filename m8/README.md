# M8 · Event-driven autoscaling with KEDA

Outline topic 2.10. You install KEDA from the pre-pulled chart, scale a queue worker from zero to ten and back to zero on the length of a Redis list, scale on a clock, and look at the HPA that KEDA quietly creates for you.

**Time:** about 1 hour 15 minutes.

Key terms: [GLOSSARY.md#m8](../GLOSSARY.md#m8)

**You need:** the baseline (kind cluster with Metrics Server). No catch-up script: everything in this module is created here and removed at the end.

All outputs below are real: a lab VM with a fresh kind cluster, 3 December 2026. Names with random suffixes, times and IP addresses will differ on yours.

## The three ideas behind this module

1. **CPU is the wrong signal for queue workers.** A worker that waits on a queue uses almost no CPU, whether 0 or 5,000 jobs are waiting. The right signal is **how much work is waiting**: the queue length, the consumer lag or the number of rows to process. The HPA from M7 can't read a queue, and it can never go below 1 replica.
2. **KEDA (Kubernetes Event-Driven Autoscaling) adds that signal and adds zero.** You write one small object, a **ScaledObject**, that says "scale Deployment X on queue Y, target N jobs per Pod, min 0, max 10". KEDA then does two jobs:
   - **0 ↔ 1 is done by the KEDA operator itself.** It checks the queue every few seconds and switches the Deployment on or off.
   - **1 ↔ N is done by an ordinary HPA** that KEDA creates for you (`keda-hpa-<name>`). KEDA feeds it the queue length as an **external metric**.
3. **KEDA plugs into Kubernetes the same way Metrics Server does.** Metrics Server serves `metrics.k8s.io`. KEDA serves `external.metrics.k8s.io` through the same aggregation layer. The HPA formula is unchanged: `replicas = ceil(current value ÷ target)`, so 50 jobs ÷ 5 per Pod = 10 Pods.

You'll see each idea in action: Exercise 1 installs the pieces, Exercise 2.3 shows the 0 → 1 → 10 → 0 split between the operator and the HPA, and Exercise 2.4 reads the external metric directly.

## Before you start

**Starting state:** kind cluster `lab`, Metrics Server running, no `keda` namespace.

```bash
lab status
kubectl get ns keda 2>/dev/null || echo "no keda yet"
lab images m8                      # load KEDA's pre-pulled images into kind (about 1 min)
cp -r ~/lab/course/m8 ~/lab/work/ && cd ~/lab/work/m8
```

**Expected:** `4 of 4 nodes Ready` and `no keda yet`.

**Why KEDA?** The HPA (M7) scales on CPU or memory, never below 1 replica. Work that arrives in a queue, a topic or on a schedule needs a different signal, and when the queue is empty the right number of workers is **zero**. KEDA adds both, without replacing the HPA.

## Exercise 1: Install KEDA and see what it adds

```bash
ls ~/lab/charts/keda-*.tgz
time helm install keda ~/lab/charts/keda-*.tgz --namespace keda --create-namespace --wait | head -6
kubectl -n keda get deploy
kubectl get crd | grep keda.sh
kubectl get apiservice v1beta1.external.metrics.k8s.io
```

**Expected:**

```
/home/student/lab/charts/keda-2.21.1.tgz
NAME: keda
LAST DEPLOYED: Thu Dec  3 22:10:34 2026
NAMESPACE: keda
STATUS: deployed
REVISION: 1
DESCRIPTION: Install complete
real	1m3s
NAME                              READY   UP-TO-DATE   AVAILABLE   AGE
keda-admission-webhooks           1/1     1            1           63s
keda-operator                     1/1     1            1           63s
keda-operator-metrics-apiserver   1/1     1            1           63s
cloudeventsources.eventing.keda.sh          2026-12-03T16:40:34Z
clustercloudeventsources.eventing.keda.sh   2026-12-03T16:40:34Z
clustertriggerauthentications.keda.sh       2026-12-03T16:40:34Z
scaledjobs.keda.sh                          2026-12-03T16:40:34Z
scaledobjects.keda.sh                       2026-12-03T16:40:34Z
triggerauthentications.keda.sh              2026-12-03T16:40:34Z
NAME                              SERVICE                                AVAILABLE   AGE
v1beta1.external.metrics.k8s.io   keda/keda-operator-metrics-apiserver   True        63s
```

The install takes about a minute when the three KEDA images come from `ghcr.io`, a few seconds when they are pre-loaded. Its notes print a large ASCII logo; `head -6` hides it.

Three Deployments, three jobs:

- **`keda-operator`** watches your ScaledObjects and moves a Deployment between 0 and 1 itself.
- **`keda-operator-metrics-apiserver`** serves queue lengths as **external metrics** to the HPA.
- **`keda-admission-webhooks`** validates your YAML.

The `external.metrics.k8s.io` APIService is served by KEDA: the same aggregation layer Metrics Server uses for `metrics.k8s.io` (M7).

## Exercise 2: Scale a worker on queue length, from zero (2.10)

**2.1 Queue and worker.**

```bash
cat 01-queue.yaml
kubectl apply -f 01-queue.yaml
kubectl rollout status deploy/queue
kubectl get deploy worker
```

**Expected:**

```
deployment.apps/queue created
service/queue created
deployment.apps/worker created
deployment "queue" successfully rolled out
NAME     READY   UP-TO-DATE   AVAILABLE   AGE
worker   0/0     0            0           1s
```

No workers until there's work. Each worker takes one job from the Redis list `jobs` (`BLPOP`) and "processes" it for 2 seconds.

**2.2 Hand the worker to KEDA.**

```bash
kubectl apply -f 02-scaledobject.yaml
kubectl get scaledobject worker
kubectl get hpa
```

**Expected:**

```
NAME     SCALETARGETKIND      SCALETARGETNAME   MIN   MAX   READY   ACTIVE   FALLBACK   PAUSED   TRIGGERS   …
worker   apps/v1.Deployment   worker            0     10    True    False    False      False    redis      …
NAME              REFERENCE           TARGETS             MINPODS   MAXPODS   REPLICAS   AGE
keda-hpa-worker   Deployment/worker   <unknown>/5 (avg)   1         10        0          9s
```

For the first few seconds `READY` and `ACTIVE` show `Unknown`; run the command again. `READY True`: KEDA accepted the ScaledObject and built its scaler (it does **not** prove the queue is reachable: see the break-fix). `ACTIVE False`: the queue is empty. KEDA created an HPA named `keda-hpa-worker` with `MINPODS 1`: an HPA can't go below 1, so at 0 the HPA is switched off and the KEDA operator itself holds the Deployment at 0.

**2.3 Put 50 jobs in the queue.** Use two terminals. Predict first: how fast do the workers appear, and how many?

```bash
# terminal A
watch -n2 "kubectl exec deploy/queue -- redis-cli LLEN jobs; kubectl get deploy worker --no-headers"
# terminal B
kubectl exec deploy/queue -- sh -c 'for i in $(seq 1 50); do redis-cli RPUSH jobs "job-$i" >/dev/null; done; redis-cli LLEN jobs'
kubectl get scaledobject worker
kubectl get hpa keda-hpa-worker
kubectl logs -l app=worker --prefix --tail=2
```

**Expected** in terminal B:

```
50
NAME     …   READY   ACTIVE   …
worker   …   True    True     …
NAME              REFERENCE           TARGETS      MINPODS   MAXPODS   REPLICAS   AGE
keda-hpa-worker   Deployment/worker   47/5 (avg)   1         10        1          21s
[pod/worker-7bf4649cb9-nqxw2/worker] 16:42:45 worker-7bf4649cb9-nqxw2 processing job-12
[pod/worker-7bf4649cb9-nqxw2/worker] 16:42:47 worker-7bf4649cb9-nqxw2 processing job-16
[pod/worker-7bf4649cb9-2428v/worker] 16:42:45 worker-7bf4649cb9-2428v processing job-13
…
```

and what terminal A showed, every 2 seconds (seconds since the jobs were pushed, replicas, queue length):

```
t=2s    1/1    49
t=7s    4/4    44
t=21s   8/8    11
t=26s   8/8    0
t=36s   10/10  0
t=51s   0/0    0
```

Read it in three phases:

1. **Activation, 2-6 s:** the KEDA operator checks the queue every 5 s (`pollingInterval`) and moves `worker` from 0 to 1 itself.
2. **Scaling, by the HPA:** from 1 upwards it's the HPA's job, at its default pace (at most +4 Pods or double every 15 s): 1, 4, 8, 10. The target is 5 jobs per replica, so 50 jobs means 10.
3. **Back to zero:** the queue was empty after 26 s (26-30 s in other runs), but the HPA only reached 10 at 36 s: it acts on numbers that are already a little old. 30 s (`cooldownPeriod`) after the queue was last non-empty, the operator takes `worker` back to 0.

Stop the `watch` with Ctrl+C.

**Why it matters:** scale-to-zero is what makes event-driven workloads cheap: nothing runs between bursts. The price is the **cold start**: the first job waits for the next poll plus a Pod start (2-6 s here, much longer for big images). Keep `minReplicaCount: 1` when latency matters more than cost.

**2.4 How KEDA turned "50 jobs" into "10 replicas".**

```bash
kubectl get hpa keda-hpa-worker -o yaml | yq '.spec.metrics'
kubectl get --raw "/apis/external.metrics.k8s.io/v1beta1/namespaces/default/s0-redis-jobs?labelSelector=scaledobject.keda.sh%2Fname%3Dworker" | jq '.items[0].value'
```

**Expected:**

```yaml
- external:
    metric:
      name: s0-redis-jobs
      selector:
        matchLabels:
          scaledobject.keda.sh/name: worker
    target:
      averageValue: "5"
      type: AverageValue
  type: External
```
```
"0"
```

The HPA has an `External` metric `s0-redis-jobs` (trigger 0, type redis, list `jobs`) with a target of 5 per replica; the raw external metrics API returns the current list length, `0` now. Same formula as M7: `ceil(50 / 5) = 10`. KEDA only supplies the number.

## Exercise 3: Scale on a schedule

The trigger fires at the start of the next minute and stops three minutes later, in India time to match the trigger's `timezone` field.

```bash
kubectl create deployment office --image=docker.io/library/nginx:stable --replicas=0
S=$(TZ=Asia/Kolkata date -d '+1 min' '+%M %H'); E=$(TZ=Asia/Kolkata date -d '+4 min' '+%M %H')
sed -e "s/START_CRON/$S * * */" -e "s/END_CRON/$E * * */" 03-cron.yaml > 03-cron.mine.yaml
TZ=Asia/Kolkata date; grep -E 'start|end' 03-cron.mine.yaml
kubectl apply -f 03-cron.mine.yaml
kubectl get deploy office -w            # Ctrl+C after it scales up and back down (about 4-5 minutes)
```

**Expected:**

```
Thu Dec  3 10:14:52 PM IST 2026
      start: "15 22 * * *"
      end: "18 22 * * *"
scaledobject.keda.sh/office-hours created
```

and, from the watch (times added here for reading):

```
22:15:23  office  1/1
22:15:39  office  3/3
22:18:23  office  0/0
```

`office` goes to 3 just after the start minute and back to 0 just after the end minute. The 23 s delay is KEDA's default `pollingInterval` of 30 s (this ScaledObject doesn't set one). Computing the times in the trigger's own time zone makes the schedule independent of the cluster's clock.

**Why it matters:** pre-scaling before a known peak (office hours, a batch window, a sale) beats reacting to it. On a real cluster, combine a cron trigger with a load trigger in one ScaledObject: KEDA takes the highest.

## Exercise 4: Where KEDA fits

| Tool | Scales on | Min | Typical use |
|---|---|---|---|
| HPA (M7) | CPU, memory, custom metrics | 1 | web and API tiers |
| KEDA ScaledObject | 70+ event sources (queues, streams, DBs, Prometheus, cron, HTTP add-on) | **0** | workers, consumers, batch |
| KEDA ScaledJob | the same | 0 | one Job per message (long, independent tasks) |
| VPA | observed usage → requests | — | right-sizing, not scaling out |
| Cluster autoscaler (OKE) | Pending Pods | — | adds nodes when Pods don't fit |

On OKE you'd point the trigger at **OCI Queue**, **OCI Streaming** (Kafka API) or a database, with credentials from a `TriggerAuthentication` (secrets or workload identity) instead of an open Redis.

## Break-fix challenge

```bash
kubectl patch scaledobject worker --type merge -p '{"spec":{"triggers":[{"type":"redis","metadata":{"address":"queue.default.svc.cluster.local:6380","listName":"jobs","listLength":"5"}}]}}'
kubectl exec deploy/queue -- sh -c 'for i in $(seq 1 20); do redis-cli RPUSH jobs "job-$i" >/dev/null; done'
sleep 30; kubectl get deploy worker
```

```
NAME     READY   UP-TO-DATE   AVAILABLE   AGE
worker   0/0     0            0           8m39s
```

Twenty jobs, zero workers. Find the cause with `kubectl get scaledobject worker`, `kubectl describe scaledobject worker` and the KEDA operator's logs, then fix it.

<details><summary>Hint, then the fix</summary>

The ScaledObject still says `READY True`; only `ACTIVE False` (`ScalerNotActive`) and no new events. KEDA checks the YAML, not whether the queue is reachable. The operator's log has the cause:

```bash
kubectl -n keda logs deploy/keda-operator | grep 'redis:' | tail -2
```
```
redis: 2026/12/03 16:50:58 pool.go:770: redis: connection pool: failed to dial after 5 attempts: dial tcp 10.96.74.194:6380: i/o timeout
```

Port **6380**: the `queue` Service only has 6379, so the packets go nowhere and each attempt waits for a timeout. KEDA can't read the queue, so it can't activate anything: a broken trigger fails "closed" (no scaling), never "open".

Fix the port: `kubectl apply -f 02-scaledobject.yaml`. The first worker starts about **70-90 s** later, not at once: the operator first waits for its pending attempts to the wrong port to time out, then builds a new scaler. Then the workers drain the queue.

</details>

## Clean-up

KEDA is a heavy component: remove it completely.

```bash
kubectl delete scaledobject --all
kubectl delete deploy office --ignore-not-found
kubectl delete -f 01-queue.yaml
helm uninstall keda -n keda --wait
kubectl delete ns keda
kubectl get crd | grep keda.sh || echo "KEDA CRDs gone"
kubectl get apiservice | grep external.metrics || echo "external metrics API gone"
```

**Expected:** both checks print "gone" (Helm removes the CRDs with the chart). If CRDs remain, `kubectl get crd -o name | grep keda.sh | xargs kubectl delete`. A stale `external.metrics.k8s.io` APIService pointing at a deleted Service makes `kubectl` print discovery warnings for every command: `kubectl delete apiservice v1beta1.external.metrics.k8s.io`.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `helm install` times out, KEDA Pods `ImagePullBackOff` | ghcr.io slow or unreachable from the VM | `kubectl -n keda describe pod`; tell the instructor |
| ScaledObject `READY False` | invalid spec (unknown trigger type, missing field) | `kubectl describe scaledobject worker` |
| `READY True`, jobs queued, `ACTIVE False`, workers at 0 | KEDA can't reach the queue: wrong address, port, list name or auth | `kubectl -n keda logs deploy/keda-operator \| grep -iE 'redis\|error' \| tail` |
| `worker` stays at 0 with jobs queued, no ScaledObject events at all | ScaledObject not applied, or targets a different Deployment name | `kubectl get scaledobject`; `spec.scaleTargetRef.name` |
| Workers never go back to 0 | jobs keep arriving, or `minReplicaCount` > 0 | `redis-cli LLEN jobs`; check the spec |
| Cron trigger never fires | start/end computed in the wrong time zone, or the minute had already passed | redo the `S=`/`E=` lines and apply again |
| Every `kubectl` command warns about `external.metrics.k8s.io` | KEDA removed but its APIService left behind | `kubectl delete apiservice v1beta1.external.metrics.k8s.io` |
