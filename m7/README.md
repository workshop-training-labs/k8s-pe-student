# M7 · Helm basics, the metrics pipeline and the Horizontal Pod Autoscaler

Outline topics 2.8 and 2.9. You take apart the Helm release you installed in M1, follow a CPU number from the kubelet to `kubectl top`, then let an HPA scale the web tier up under load and back down when it stops.

**Time:** about 1 hour 30 minutes.

**You need:** the baseline (kind cluster, Metrics Server from M1, `localhost/web:1.0` in kind). Behind? `lab start m7`.

> **DRAFT, not yet tested on a lab VM.** Blocks marked **Expected (draft)** describe what should happen; the test run replaces them with real output.

## Before you start

**Starting state:** kind cluster `lab`, Metrics Server installed with Helm in `kube-system`, `localhost/web:1.0` loaded.

```bash
lab status
helm list -n kube-system
kubectl top nodes
cp -r ~/lab/course/m7 ~/lab/work/ && cd ~/lab/work/m7
```

**Expected (draft):** `helm list` shows `metrics-server` with `STATUS deployed`, `REVISION 1`. `kubectl top nodes` prints CPU and memory for all 4 nodes.

## Exercise 1: What a Helm release really is (2.8)

**1.1 Chart, values, release.**

```bash
ls ~/lab/charts/
helm show chart ~/lab/charts/metrics-server-*.tgz
helm show values ~/lab/charts/metrics-server-*.tgz | less       # every setting the chart offers
helm get values metrics-server -n kube-system                    # only what YOU set
helm get values metrics-server -n kube-system --all | head -20   # the merged result
```

A **chart** is a package of templates plus default values. A **release** is one installation of a chart into a namespace, with a name. Your M1 command set one value (`args={--kubelet-insecure-tls}`); everything else comes from the chart's defaults.

**1.2 What Helm sent to the API server.**

```bash
helm get manifest metrics-server -n kube-system | grep -E '^kind:' | sort | uniq -c
kubectl get secret -n kube-system -l owner=helm
helm history metrics-server -n kube-system
```

**Expected (draft):** about ten objects (Deployment, Service, ServiceAccount, ClusterRoles and bindings, the `APIService`). One Secret `sh.helm.release.v1.metrics-server.v1`: Helm keeps each revision's manifest and values there, compressed, in the release's namespace. That's the whole "Helm database".

**1.3 Upgrade, then roll back.**

```bash
helm upgrade metrics-server ~/lab/charts/metrics-server-*.tgz -n kube-system \
  --reuse-values --set replicas=2 --wait
kubectl -n kube-system get deploy metrics-server
helm history metrics-server -n kube-system
helm rollback metrics-server 1 -n kube-system --wait
helm history metrics-server -n kube-system
kubectl -n kube-system get deploy metrics-server
```

**Expected (draft):** `READY 2/2` after the upgrade, revisions 1 and 2 in the history, then a revision 3 described as `Rollback to 1` and `READY 1/1`. A rollback is a new revision: history is never rewritten.

**Why `--reuse-values`?** Without it, `helm upgrade` starts again from the chart's defaults plus only the `--set` you typed now, and silently drops `--kubelet-insecure-tls`. Metrics Server would then fail on kind's self-signed kubelet certificates. In real pipelines, keep values in a file in Git and always pass `-f values.yaml`.

**1.4 Render without installing.**

```bash
helm template ms ~/lab/charts/metrics-server-*.tgz --set replicas=3 | grep -A2 'kind: Deployment' | head
helm upgrade metrics-server ~/lab/charts/metrics-server-*.tgz -n kube-system --reuse-values --set replicas=2 --dry-run=server | head -20
```

`helm template` renders locally and never talks to the cluster; `--dry-run=server` renders and sends it to the API server for validation without saving anything. M18 writes a chart of your own.

## Exercise 2: Where `kubectl top` numbers come from (2.9)

```bash
kubectl get apiservice v1beta1.metrics.k8s.io
kubectl get --raw /apis/metrics.k8s.io/v1beta1/nodes | jq '.items[] | {node: .metadata.name, cpu: .usage.cpu, mem: .usage.memory}'
kubectl get --raw "/api/v1/nodes/lab-worker/proxy/metrics/resource" | grep -E '^(node_cpu|node_memory)'
kubectl top pods -A --sort-by=cpu | head
```

**Expected (draft):** the APIService is `Available True` and points at `kube-system/metrics-server`. The raw API returns the same numbers as `kubectl top`, in nanocores (`n`) and KiB (`Ki`). The kubelet endpoint shows cumulative counters (`node_cpu_usage_seconds_total`).

The pipeline: the **kubelet** measures containers (through containerd and cgroups) and exposes `/metrics/resource`; **Metrics Server** scrapes every kubelet every 15 s, keeps only the latest value in memory and serves it as the **`metrics.k8s.io` API** through the aggregation layer. `kubectl top`, the HPA and the VPA all read that API. There is no history: for graphs you need Prometheus.

## Exercise 3: Run the web tier with resource requests

```bash
kubectl apply -f 01-web.yaml
kubectl rollout status deploy/web
curl -s localhost:30080/healthz; echo
kubectl top pod -l app=web
```

**Expected (draft):** one web Pod, `{"status":"ok"}`, and a few millicores of CPU when idle. The request is 50m: that's what "100%" means to the HPA.

## Exercise 4: Autoscale on CPU (2.9)

**4.1 Create the HPA.**

```bash
cat 02-hpa.yaml
kubectl apply -f 02-hpa.yaml
kubectl get hpa web
```

**Expected (draft):** `TARGETS cpu: 2%/60%` (or `<unknown>/60%` for the first 15-30 s, until Metrics Server has a sample), `MINPODS 1`, `MAXPODS 6`, `REPLICAS 1`.

**4.2 Load it.** Use two terminals.

```bash
# terminal A
kubectl get hpa web -w
# terminal B: 20 parallel clients for 3 minutes
ab -t 180 -n 10000000 -c 20 http://127.0.0.1:30080/healthz
```

**Expected (draft):** within about 30 seconds `TARGETS` climbs well over 60% and `REPLICAS` goes 1, 3, 5, 6 (at most +2 Pods every 15 s, as `behavior.scaleUp` says). Average CPU per Pod drops as Pods are added. `ab` reports `Failed requests: 0`.

The controller runs every 15 s and computes `desired = ceil(current × actual / target)`. With 1 Pod at 300%: `ceil(1 × 300/60) = 5`.

**4.3 Watch it scale down.** Leave terminal A running after `ab` finishes.

**Expected (draft):** CPU falls to a few percent, but replicas stay up for 60 s (`stabilizationWindowSeconds`), then halve every 30 s down to 1. The default window is **5 minutes**, which is why HPAs seem "slow" to scale down in real clusters: it prevents flapping.

```bash
kubectl describe hpa web | sed -n '/Events/,$p'
```

**4.4 What the HPA can't do.**

| Question | Answer |
|---|---|
| Scale on memory? | Yes (`name: memory`), but most runtimes don't give memory back, so it rarely scales down |
| Scale to zero? | No, minimum 1. KEDA (M8) can |
| Scale on requests per second, queue length? | Only with custom or external metrics (Prometheus Adapter, KEDA) |
| Fix a Pod that needs more CPU, not more copies? | No: that's the VPA's job; don't run both on CPU for the same Deployment |
| Add nodes when Pods are Pending? | No: that's the cluster autoscaler (on OKE, a node pool add-on) |

## Break-fix challenge

```bash
kubectl patch deploy web --type=json -p '[{"op":"remove","path":"/spec/template/spec/containers/0/resources"}]'
kubectl rollout status deploy/web
sleep 60; kubectl get hpa web
```

The HPA no longer scales. Find out why using only `kubectl describe hpa web`, and fix it **without** deleting the HPA.

<details><summary>Hint, then the fix</summary>

`TARGETS` shows `cpu: <unknown>/60%` and the events say `failed to get cpu utilization: missing request for cpu in container web`. Utilization is a percentage **of the request**; with no request there is nothing to divide by. Put the request back: `kubectl apply -f 01-web.yaml` (or `kubectl set resources deploy web --requests=cpu=50m,memory=64Mi --limits=cpu=500m,memory=256Mi`). A LimitRange with default requests (M3) prevents this class of problem namespace-wide.

</details>

## Clean-up

Metrics Server stays: it's part of the baseline.

```bash
kubectl delete -f 02-hpa.yaml -f 01-web.yaml --ignore-not-found
helm history metrics-server -n kube-system | tail -1      # deployed, 1 replica
kubectl -n kube-system get deploy metrics-server
```

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `kubectl top` says `Metrics API not available` | Metrics Server not running, or upgraded without `--kubelet-insecure-tls` | `helm get values metrics-server -n kube-system`; `helm rollback metrics-server 1 -n kube-system` or `lab start m7` |
| `helm upgrade` fails with `another operation (install/upgrade/rollback) is in progress` | an interrupted upgrade left the release `pending-upgrade` | `helm history metrics-server -n kube-system`; `helm rollback metrics-server <last deployed> -n kube-system` |
| HPA `TARGETS <unknown>` for more than a minute | no CPU request, or Metrics Server down | `kubectl describe hpa web` |
| `ab: command not found` | old golden image | run the load in-cluster: `kubectl run load --image=docker.io/library/busybox:latest -- sh -c 'while true; do wget -q -O- http://web-nodeport/healthz >/dev/null; done'`, delete it afterwards |
| `ab` reports `apr_socket_recv: Connection reset by peer` | `localhost` resolved to `::1` | use `127.0.0.1` as written |
| Replicas never go above 1 | load too light for this VM | raise `-c` to 50, or lower `averageUtilization` to 30 |
