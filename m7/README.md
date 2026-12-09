# M7 · Helm basics, the metrics pipeline and the Horizontal Pod Autoscaler

Outline topics 2.8 and 2.9. You take apart the Helm release you installed in M1, follow a CPU number from the kubelet to `kubectl top`, then let an HPA scale the web tier up under load and back down when it stops.

**Time:** about 1 hour 30 minutes.

Key terms: [GLOSSARY.md#m7](../GLOSSARY.md#m7)

**You need:** the baseline (kind cluster, Metrics Server from M1, `localhost/web:1.0` in kind). Behind? `lab start m7`.

All outputs below are real: a lab VM with a fresh kind cluster, 3 December 2026. Names with random suffixes and timestamps will differ on yours.

## Before you start

**Starting state:** kind cluster `lab`, Metrics Server installed with Helm in `kube-system`, `localhost/web:1.0` loaded.

```bash
lab status
helm list -n kube-system
kubectl top nodes
cp -r ~/lab/course/m7 ~/lab/work/ && cd ~/lab/work/m7
```

**Expected:**

```
NAME          	NAMESPACE  	REVISION	UPDATED                    	STATUS  	CHART                	APP VERSION
metrics-server	kube-system	1       	2026-12-03 20:27:29 +0530 IST	deployed	metrics-server-3.14.0	0.9.0
NAME                CPU(cores)   CPU(%)   MEMORY(bytes)   MEMORY(%)
lab-control-plane   61m          1%       779Mi           2%
lab-worker          10m          0%       234Mi           0%
lab-worker2         13m          0%       261Mi           0%
lab-worker3         9m           0%       231Mi           0%
```

`REVISION` may be higher if you upgraded the release since M1; that's fine as long as `STATUS` is `deployed`.

## Exercise 1: What a Helm release really is (2.8)

**1.1 Chart, values, release.**

```bash
ls ~/lab/charts/
helm show chart ~/lab/charts/metrics-server-*.tgz | grep -E '^(name|version|appVersion|type):'
helm show values ~/lab/charts/metrics-server-*.tgz | less       # every setting the chart offers; q to quit
helm get values metrics-server -n kube-system                    # only what YOU set
helm get values metrics-server -n kube-system --all | head -20   # the merged result
```

**Expected (shortened):**

```
appVersion: 0.9.0
name: metrics-server
type: application
version: 3.14.0
USER-SUPPLIED VALUES:
args:
- --kubelet-insecure-tls
COMPUTED VALUES:
addonResizer:
  enabled: false
…
```

A **chart** is a package of templates plus default values. `version` is the chart's version, `appVersion` the version of the software inside it. A **release** is one installation of a chart into a namespace, with a name. Your M1 command set one value (`args={--kubelet-insecure-tls}`); everything else comes from the chart's defaults.

**1.2 What Helm sent to the API server.**

```bash
helm get manifest metrics-server -n kube-system | grep -E '^kind:' | sort | uniq -c
kubectl get secret -n kube-system -l owner=helm
helm history metrics-server -n kube-system
```

**Expected:**

```
      1 kind: APIService
      2 kind: ClusterRole
      2 kind: ClusterRoleBinding
      1 kind: Deployment
      1 kind: RoleBinding
      1 kind: Service
      1 kind: ServiceAccount
NAME                                   TYPE                 DATA   AGE
sh.helm.release.v1.metrics-server.v1   helm.sh/release.v1   1      78m
REVISION	UPDATED                 	STATUS  	CHART                	APP VERSION	DESCRIPTION
1       	Thu Dec  3 20:27:29 2026	deployed	metrics-server-3.14.0	0.9.0      	Install complete
```

Nine objects, and one Secret. Helm keeps each revision's rendered manifest and values in a Secret of type `helm.sh/release.v1`, compressed, in the release's namespace. That's the whole "Helm database": no server side, nothing outside the cluster.

**1.2b Look inside the release Secret.** Helm stores the release as JSON, gzips it and base64-encodes it into the Secret's `release` field; Kubernetes base64-encodes every Secret value once more. So: decode twice, then gunzip.

```bash
REL=$(kubectl get secret -n kube-system sh.helm.release.v1.metrics-server.v1 -o jsonpath='{.data.release}' | base64 -d | base64 -d | gunzip)
echo "$REL" | jq -c 'keys'                                 # what one revision holds
echo "$REL" | jq -r '.chart.templates[].name' | head -5     # the chart itself: its template files
echo "$REL" | jq -r '.chart.templates[] | select(.name=="templates/deployment.yaml") | .data' | base64 -d | sed -n 11,13p
echo "$REL" | jq -r '.manifest' | awk '/^kind: Deployment/{d=1} d && /^spec:/{print; getline; print; exit}'   # the same lines, rendered
echo "$REL" | jq -c '{chart_default_replicas: .chart.values.replicas, you_set: .config}'
```

**Expected:**

```
["apply_method","chart","config","info","manifest","name","namespace","version"]
templates/NOTES.txt
templates/_helpers.tpl
templates/apiservice.yaml
templates/certificate.yaml
templates/clusterrole-aggregated-reader.yaml
spec:
  replicas: {{ .Values.replicas }}
  {{- if not (has (quote .Values.revisionHistoryLimit) (list "" (quote ""))) }}
spec:
  replicas: 1
{"chart_default_replicas":1,"you_set":{"args":["--kubelet-insecure-tls"]}}
```

The template list may be in a different order on yours. `apply_method` is new in Helm 4 (`ssa` = server-side apply, the Helm 4 default; Helm 3 has no such key). One revision holds:

| Key | What it is | Same as |
|---|---|---|
| `chart` | the whole chart, unpacked: `Chart.yaml` (`metadata`), default values (`values`), every template **before** rendering, other files | the `.tgz` contents |
| `config` | only the values you supplied | `helm get values` |
| `manifest` | the YAML Helm sent, **after** rendering | `helm get manifest` |
| `info` | status, timestamps, description, the chart's notes | `helm status` |

**Why it matters:** this is how `helm get` and `helm rollback` work with no server and no `.tgz`: everything is in the cluster. It's also why the Secret type matters: values often hold passwords, and anyone allowed to `get secrets` in the namespace can read every value ever set on the release, in plain text after these three steps. Each revision is a full copy, so long histories cost etcd space (`--history-max`, default 10).

**1.3 Upgrade, then roll back.** Predict first: how long does each take?

```bash
time helm upgrade metrics-server ~/lab/charts/metrics-server-*.tgz -n kube-system \
  --reuse-values --set replicas=2 --wait
kubectl -n kube-system get deploy metrics-server
time helm rollback metrics-server 1 -n kube-system --wait
helm history metrics-server -n kube-system
kubectl -n kube-system get deploy metrics-server
```

**Expected:**

```
Release "metrics-server" has been upgraded. Happy Helming!
…
REVISION: 2
real	0m21s
NAME             READY   UP-TO-DATE   AVAILABLE   AGE
metrics-server   2/2     2            2           78m
Rollback was a success! Happy Helming!
real	0m1s
REVISION	UPDATED                 	STATUS    	CHART                	APP VERSION	DESCRIPTION
1       	Thu Dec  3 20:27:29 2026	superseded	metrics-server-3.14.0	0.9.0      	Install complete
2       	Thu Dec  3 21:45:42 2026	superseded	metrics-server-3.14.0	0.9.0      	Upgrade complete
3       	Thu Dec  3 21:46:03 2026	deployed  	metrics-server-3.14.0	0.9.0      	Rollback to 1
NAME             READY   UP-TO-DATE   AVAILABLE   AGE
metrics-server   1/1     1            1           78m
```

The upgrade waited 21 s for the second Pod to become Ready; the rollback only had to remove one, so it took 1 s. A rollback is a **new revision** (3, "Rollback to 1"): history is never rewritten, and there is now a third Secret.

**Why `--reuse-values`?** Without it, `helm upgrade` starts again from the chart's defaults plus only the `--set` you typed now, and silently drops `--kubelet-insecure-tls`. Metrics Server would then fail on kind's self-signed kubelet certificates and `kubectl top` would stop working. In real pipelines, keep values in a file in Git and always pass `-f values.yaml`.

**1.4 Render without installing.**

```bash
helm template ms ~/lab/charts/metrics-server-*.tgz --set replicas=3 | grep -A2 'kind: Deployment'
helm upgrade metrics-server ~/lab/charts/metrics-server-*.tgz -n kube-system \
  --reuse-values --set replicas=2 --dry-run=server | head -9
helm history metrics-server -n kube-system | tail -1
```

**Expected:**

```
kind: Deployment
metadata:
  name: ms-metrics-server
Release "metrics-server" has been upgraded. Happy Helming!
NAME: metrics-server
LAST DEPLOYED: Thu Dec  3 21:46:04 2026
NAMESPACE: kube-system
STATUS: pending-upgrade
REVISION: 4
DESCRIPTION: Dry run complete
…
3       	Thu Dec  3 21:46:03 2026	deployed  	metrics-server-3.14.0	0.9.0      	Rollback to 1
```

`helm template` renders locally and never talks to the cluster (the release name `ms` shows up in the object names). `--dry-run=server` renders, sends everything to the API server for validation, and saves nothing. Don't be misled by its "has been upgraded", `pending-upgrade` and `REVISION: 4`: that's the release it *would* create. The history still ends at revision 3. M18 writes a chart of your own.

## Exercise 2: Where `kubectl top` numbers come from (2.9)

```bash
kubectl get apiservice v1beta1.metrics.k8s.io
kubectl get --raw /apis/metrics.k8s.io/v1beta1/nodes | jq -c '.items[] | {node: .metadata.name, cpu: .usage.cpu, mem: .usage.memory}'
kubectl get --raw "/api/v1/nodes/lab-worker/proxy/metrics/resource" | grep -E '^(node_cpu|node_memory)'
kubectl top pods -A --sort-by=cpu | head -6
```

**Expected:**

```
NAME                     SERVICE                      AVAILABLE   AGE
v1beta1.metrics.k8s.io   kube-system/metrics-server   True        78m
{"node":"lab-control-plane","cpu":"62580919n","mem":"810316Ki"}
{"node":"lab-worker","cpu":"9615992n","mem":"238316Ki"}
{"node":"lab-worker2","cpu":"12436950n","mem":"267816Ki"}
{"node":"lab-worker3","cpu":"12300089n","mem":"264136Ki"}
node_cpu_usage_seconds_total 233.725843 1796314571763
node_memory_working_set_bytes 2.44350976e+08 1796314571763
NAMESPACE     NAME                                        CPU(cores)   MEMORY(bytes)
kube-system   kube-apiserver-lab-control-plane            15m          256Mi
kube-system   etcd-lab-control-plane                      12m          61Mi
kube-system   kube-controller-manager-lab-control-plane   11m          82Mi
kube-system   kube-scheduler-lab-control-plane            4m           25Mi
kube-system   metrics-server-55c6b8755f-zqdpt             2m           24Mi
```

The raw API gives the same numbers `kubectl top` rounds: `9615992n` nanocores is `10m`, `238316Ki` is `232Mi`. The kubelet itself only has a **cumulative counter** (233.7 CPU-seconds since the node started) plus a timestamp; Metrics Server turns two samples into a rate.

The pipeline: the **kubelet** measures containers (through containerd and cgroups) and exposes `/metrics/resource`; **Metrics Server** scrapes every kubelet every 15 s, keeps only the latest value in memory and serves it as the **`metrics.k8s.io` API** through the aggregation layer (that's the `APIService` object from 1.2). `kubectl top`, the HPA and the VPA all read that API. There is no history: for graphs you need Prometheus.

## Exercise 3: Run the web tier with resource requests

```bash
kubectl apply -f 01-web.yaml
kubectl rollout status deploy/web
curl -s localhost:30080/healthz; echo
kubectl top pod -l app=web           # again after a minute
```

**Expected:**

```
deployment.apps/web created
service/web-nodeport created
deployment "web" successfully rolled out
{"status":"ok"}
NAME                  CPU(cores)   MEMORY(bytes)
web-f8876446b-6st9n   60m          39Mi
```

The first sample includes start-up; a minute later the idle Pod uses `2m`. The CPU request is 50m: that's what "100%" means to the HPA, so the idle Pod is at 4%.

## Exercise 4: Autoscale on CPU (2.9)

**4.1 Create the HPA.**

```bash
cat 02-hpa.yaml
kubectl apply -f 02-hpa.yaml
kubectl get hpa web
sleep 30; kubectl get hpa web
```

**Expected:**

```
NAME   REFERENCE        TARGETS              MINPODS   MAXPODS   REPLICAS   AGE
web    Deployment/web   cpu: <unknown>/60%   1         6         0          0s
NAME   REFERENCE        TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
web    Deployment/web   cpu: 4%/60%   1         6         1          30s
```

`<unknown>` for the first 15-30 s is normal: the HPA controller hasn't run yet.

**4.2 Load it.** Use two terminals. Predict first: how many replicas, and how fast?

```bash
# terminal A
kubectl get hpa web -w
# terminal B: 20 parallel clients for 3 minutes
ab -t 180 -n 10000000 -c 20 http://127.0.0.1:30080/healthz
```

**Expected** (terminal A, one line every 15 s; the `t=` column is seconds since `ab` started):

```
t=0s    cpu: 4%/60%      1
t=30s   cpu: 230%/60%    1
t=45s   cpu: 1000%/60%   3
t=60s   cpu: 958%/60%    5
t=75s   cpu: 742%/60%    6
t=120s  cpu: 427%/60%    6
t=181s  cpu: 421%/60%    6
```

and in terminal B:

```
Time taken for tests:   180.001 seconds
Complete requests:      254298
Failed requests:        0
Requests per second:    1412.76 [#/sec] (mean)
```

The controller runs every 15 s and computes `desired = ceil(current × actual / target)`. With 1 Pod at 1000%: `ceil(1 × 1000/60) = 17`. Two limits apply: `maxReplicas: 6`, and the `scaleUp` policy that allows at most +2 Pods every 15 s. So 1, 3, 5, 6 in 45 seconds.

Why exactly 1000%? The CPU **limit** is 500m, which is 10 × the 50m request: one Pod can't measure more. Why still over 400% at 6 replicas? The VM itself is now the bottleneck (`ab` and six Pods share its cores), and the HPA can't add a seventh. On OKE, that's when the cluster autoscaler adds a node.

**4.3 Watch it scale down.** Leave terminal A running after `ab` finishes.

**Expected:**

```
t=226s  cpu: 126%/60%    6
t=241s  cpu: 4%/60%      6
t=286s  cpu: 4%/60%      6
t=301s  cpu: 4%/60%      3
t=331s  cpu: 4%/60%      1
```

CPU is back at 4% within a minute of `ab` stopping, but the replicas stay at 6 for another 60 s (`stabilizationWindowSeconds: 60`), then halve: 6, 3, 1. The default window is **5 minutes**, which is why HPAs seem slow to scale down in real clusters: it prevents flapping when load comes in bursts.

```bash
kubectl describe hpa web | sed -n '/Events/,$p'
```

```
  Normal  SuccessfulRescale  6m41s  horizontal-pod-autoscaler  New size: 3; reason: cpu resource utilization (percentage of request) above target
  Normal  SuccessfulRescale  6m26s  horizontal-pod-autoscaler  New size: 5; reason: cpu resource utilization (percentage of request) above target
  Normal  SuccessfulRescale  6m11s  horizontal-pod-autoscaler  New size: 6; reason: cpu resource utilization (percentage of request) above target
  Normal  SuccessfulRescale  2m26s  horizontal-pod-autoscaler  New size: 3; reason: All metrics below target
  Normal  SuccessfulRescale  116s   horizontal-pod-autoscaler  New size: 1; reason: All metrics below target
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

```
NAME   REFERENCE        TARGETS              MINPODS   MAXPODS   REPLICAS   AGE
web    Deployment/web   cpu: <unknown>/60%   1         6         1          8m55s
```

The HPA no longer scales. Find out why using only `kubectl describe hpa web`, and fix it **without** deleting the HPA.

<details><summary>What the setup commands do (open this if you'd rather not guess at the first line)</summary>

**Line 1** edits the live Deployment `web` in place with a **JSON Patch** (`--type=json`): an exact list of operations on fields, addressed by a path.

```
kubectl patch deploy web                  # change the live Deployment "web"; no YAML file involved
  --type=json                             # JSON Patch (RFC 6902): exact operations on exact paths
  -p '[{"op":"remove",                    # the operation: delete...
        "path":"/spec/template/spec/containers/0/resources"}]'   # ...this field
```

The path walks the object like folders: `spec` → `template` (the Pod blueprint) → `spec` → `containers` → `0` (the first container, `web`) → `resources`. So it deletes the whole `resources:` block of that container:

```yaml
containers:
- name: web
  image: localhost/web:1.0
  resources:                               # <- this block is removed
    requests: {cpu: 50m, memory: 64Mi}
    limits:   {cpu: 500m, memory: 256Mi}
```

**Line 2:** anything under `spec.template` is part of the Pod blueprint, so the change starts a rolling update; `rollout status` waits until the new Pods have replaced the old ones.

**Line 3:** waits a minute so the HPA has tried a few times, then shows what it sees.

`kubectl patch` has three types. The default (`strategic`) merges a partial YAML into the object, and lists such as `containers` are matched by `name`. `merge` also takes a partial object, but replaces lists whole. `json`, used here, is the easiest way to *remove* a field or to point at one list entry by its index. The catch is that `/containers/0` depends on the order of the list.

</details>

<details><summary>Hint, then the fix</summary>

Look at `Conditions`, not only `Events`: `ScalingActive False … FailedGetResourceMetric … failed to get cpu utilization: missing request for cpu in container web of Pod web-…`. (The first events after the rollout say `no metrics returned` and `pods might be unready`: that's only the new Pod being too young to have a sample.) Utilization is a percentage **of the request**; with no request there is nothing to divide by. Put the request back: `kubectl apply -f 01-web.yaml` (or `kubectl set resources deploy web --requests=cpu=50m,memory=64Mi --limits=cpu=500m,memory=256Mi`). About 45 s later `TARGETS` reads `cpu: 4%/60%` again. A LimitRange with default requests (M3) prevents this class of problem namespace-wide.

</details>

## Clean-up

Metrics Server stays: it's part of the baseline.

```bash
kubectl delete -f 02-hpa.yaml -f 01-web.yaml --ignore-not-found
helm history metrics-server -n kube-system | tail -1      # deployed
kubectl -n kube-system get deploy metrics-server          # 1/1
```

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `kubectl top` says `Metrics API not available` | Metrics Server not running, or upgraded without `--reuse-values` (lost `--kubelet-insecure-tls`) | `helm get values metrics-server -n kube-system`; `helm rollback metrics-server 1 -n kube-system`, or `lab start m7` (reinstalls it with the right value) |
| `helm upgrade` fails with `another operation (install/upgrade/rollback) is in progress` | an interrupted upgrade left the release `pending-upgrade` | `helm history metrics-server -n kube-system`; `helm rollback metrics-server <last deployed> -n kube-system` |
| `--dry-run=server` says `pending-upgrade`, `REVISION: 4` | that's what it would do; nothing was saved | `helm history` still ends at the last real revision |
| HPA `TARGETS <unknown>` for more than a minute | no CPU request, or Metrics Server down | `kubectl describe hpa web`, read `Conditions` |
| `ab: command not found` | your VM was set up before `ab` was added | run the load in-cluster: `kubectl run load --image=docker.io/library/busybox:latest --image-pull-policy=IfNotPresent -- sh -c 'while true; do wget -q -O- http://web-nodeport/healthz >/dev/null; done'`, delete it afterwards |
| `ab` reports `apr_socket_recv: Connection reset by peer` | `localhost` resolved to `::1` | use `127.0.0.1` as written |
| Replicas never go above 1 | load too light for this VM | raise `-c` to 50, or lower `averageUtilization` to 30 |
