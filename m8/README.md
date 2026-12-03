# M8 · Event-driven autoscaling with KEDA

Outline topic 2.10. You install KEDA from the pre-pulled chart, scale a queue worker from zero to ten and back to zero on the length of a Redis list, scale on a clock, and look at the HPA that KEDA quietly creates for you.

**Time:** about 1 hour 15 minutes.

**You need:** the baseline (kind cluster with Metrics Server). No catch-up script: everything in this module is created here and removed at the end.

> **DRAFT, not yet tested on a lab VM.** Blocks marked **Expected (draft)** describe what should happen; the test run replaces them with real output.

## Before you start

**Starting state:** kind cluster `lab`, Metrics Server running, no `keda` namespace.

```bash
lab status
lab images m8                      # load this module's pre-pulled images into kind (1-3 min)
kubectl get ns keda 2>/dev/null || echo "no keda yet"
cp -r ~/lab/course/m8 ~/lab/work/ && cd ~/lab/work/m8
```

**Why KEDA?** The HPA (M7) scales on CPU or memory, never below 1 replica. Work that arrives in a queue, a topic or on a schedule needs a different signal, and when the queue is empty the right number of workers is **zero**. KEDA adds both, without replacing the HPA.

## Exercise 1: Install KEDA and see what it adds

```bash
ls ~/lab/charts/keda-*.tgz
helm install keda ~/lab/charts/keda-*.tgz --namespace keda --create-namespace --wait
kubectl -n keda get deploy,pods
kubectl get crd | grep keda.sh
kubectl get apiservice v1beta1.external.metrics.k8s.io
```

**Expected (draft):** three Deployments in `keda`: `keda-operator` (watches your ScaledObjects and does 0↔1 itself), `keda-operator-metrics-apiserver` (serves queue lengths as **external metrics** to the HPA) and `keda-admission-webhooks` (validates your YAML). CRDs `scaledobjects.keda.sh`, `scaledjobs.keda.sh`, `triggerauthentications.keda.sh` and friends. The `external.metrics.k8s.io` APIService is `Available True`, served by KEDA: the same aggregation layer Metrics Server uses for `metrics.k8s.io`.

## Exercise 2: Scale a worker on queue length, from zero (2.10)

**2.1 Queue and worker.**

```bash
cat 01-queue.yaml
kubectl apply -f 01-queue.yaml
kubectl rollout status deploy/queue
kubectl get deploy worker
```

**Expected (draft):** `queue` 1/1; `worker` `0/0`: no workers until there's work.

**2.2 Hand the worker to KEDA.**

```bash
kubectl apply -f 02-scaledobject.yaml
kubectl get scaledobject worker
kubectl get hpa
```

**Expected (draft):** the ScaledObject shows `READY True`, `ACTIVE False` (queue empty). KEDA created an HPA named `keda-hpa-worker` with `MINPODS 1`: below 1, the HPA is switched off and the KEDA operator itself holds the Deployment at 0.

**2.3 Put 50 jobs in the queue.** Use two terminals.

```bash
# terminal A
kubectl get deploy worker -w
# terminal B
kubectl exec deploy/queue -- sh -c 'for i in $(seq 1 50); do redis-cli RPUSH jobs "job-$i" >/dev/null; done; redis-cli LLEN jobs'
kubectl get scaledobject worker
kubectl get hpa keda-hpa-worker
```

**Expected (draft):** `LLEN` prints `50`. Within 5-10 seconds terminal A shows `worker` going 0 → 1 (the operator **activates** it), then the HPA takes over: `50 / 5 = 10` replicas, capped by `maxReplicaCount`. The ScaledObject is `ACTIVE True`.

**2.4 Watch the queue drain.**

```bash
watch -n2 "kubectl exec deploy/queue -- redis-cli LLEN jobs; kubectl get deploy worker --no-headers"
kubectl logs -l app=worker --prefix --tail=3
```

**Expected (draft):** ten workers take a job every 2 s each, so 50 jobs are gone in about 10-15 s. Then replicas go down, and **30 s** (`cooldownPeriod`) after the queue was last non-empty, `worker` is back at `0/0`.

**Why it matters:** scale-to-zero is what makes event-driven workloads cheap: nothing runs between bursts. The price is the **cold start**: the first job waits for a Pod to start (seconds here, much longer for big images). Keep `minReplicaCount: 1` when latency matters more than cost.

**2.5 How KEDA turned "50 jobs" into "10 replicas".**

```bash
kubectl get hpa keda-hpa-worker -o yaml | yq '.spec.metrics'
kubectl get --raw "/apis/external.metrics.k8s.io/v1beta1/namespaces/default/s0-redis-jobs?labelSelector=scaledobject.keda.sh%2Fname%3Dworker" | jq '.items[0].value'
```

**Expected (draft):** the HPA has an `External` metric `s0-redis-jobs` with `averageValue: 5`; the raw external metrics API returns the current list length (`0` now). Same formula as M7: `ceil(50 / 5) = 10`. KEDA only supplies the number.

## Exercise 3: Scale on a schedule

```bash
kubectl create deployment office --image=docker.io/library/nginx:stable --replicas=0
S=$(TZ=Asia/Kolkata date -d '+1 min' '+%M %H'); E=$(TZ=Asia/Kolkata date -d '+4 min' '+%M %H')
sed -e "s/START_CRON/$S * * */" -e "s/END_CRON/$E * * */" 03-cron.yaml > 03-cron.mine.yaml
TZ=Asia/Kolkata date; grep -E 'start|end' 03-cron.mine.yaml
kubectl apply -f 03-cron.mine.yaml
kubectl get deploy office -w            # Ctrl+C after it scales up and back down (about 5 minutes)
```

**Expected (draft):** at the start minute `office` goes to 3/3; three minutes later it returns to 0 (after the 10 s cooldown). Both times are computed in India time to match the trigger's `timezone` field, which makes the schedule independent of the cluster's own clock.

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

Twenty jobs, zero workers. Find the cause with `kubectl get scaledobject worker`, `kubectl describe scaledobject worker` and the KEDA operator's logs, then fix it.

<details><summary>Hint, then the fix</summary>

`READY False`; the events and `kubectl -n keda logs deploy/keda-operator | tail` show `connection refused` on port **6380**. KEDA can't read the queue, so it can't activate anything: a broken trigger fails "closed" (no scaling), never "open". Fix the port: `kubectl apply -f 02-scaledobject.yaml`. The workers start within seconds and drain the queue.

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

**Expected (draft):** both checks print "gone". If CRDs remain, `kubectl get crd -o name | grep keda.sh | xargs kubectl delete`. A stale `external.metrics.k8s.io` APIService pointing at a deleted Service makes `kubectl` print discovery warnings for every command: `kubectl delete apiservice v1beta1.external.metrics.k8s.io`.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `helm install` times out, KEDA Pods `ImagePullBackOff` | KEDA images not pre-pulled and ghcr.io slow or rate-limited | `kubectl -n keda describe pod`; tell the instructor (image list) |
| ScaledObject `READY False` | wrong address, list name or auth | `kubectl describe scaledobject worker`; operator logs |
| `worker` stays at 0 with jobs queued | ScaledObject not applied, or targets a different Deployment name | `kubectl get scaledobject`; `spec.scaleTargetRef.name` |
| Workers never go back to 0 | jobs keep arriving, or `minReplicaCount` > 0 | `redis-cli LLEN jobs`; check the spec |
| Cron trigger never fires | start/end computed in the wrong timezone, or minute already passed | redo the `S=`/`E=` lines and apply again |
| Every `kubectl` command warns about `external.metrics.k8s.io` | KEDA removed but its APIService left behind | `kubectl delete apiservice v1beta1.external.metrics.k8s.io` |
