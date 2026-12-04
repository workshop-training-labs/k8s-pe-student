# M17 · Logging: from `kubectl logs` to a log pipeline

> **DRAFT by the publisher (claude.ai), 4 Dec 2026. Not yet tested on a lab VM.** Every **Expected** block marked *(draft)* shows the expected shape; the engine replaces it with real output. It uses only images already in the 4 Dec golden image: `localhost/web:1.0`, curl and busybox, plus `cr.fluentbit.io/fluent/fluent-bit:5.2.1` and the fluent-bit chart in `~/lab/charts`. Exercise 6 (OCI Logging): decision B, instructor demo plus a student search; needs Asad's IAM (handoff/iam/oci-logging-m17-policy.txt).

Outline topic 5.1. You find one failing request among three replicas with label-based `kubectl logs`, read a crashed container's previous logs, look at the log files on the node and how they rotate, then build the cluster-level pattern: Fluent Bit on every node, adding Kubernetes metadata and shipping to a backend. Finally you see the same pattern on OKE with OCI Logging.

**Time:** about 1 hour 45 minutes.

**You need:** the baseline (kind cluster `lab` with `localhost/web:1.0`). Behind? `lab start m17`. Fluent Bit is installed here and removed in the clean-up.

## Before you start

**Starting state:** kind cluster `lab`, context `kind-lab`, `localhost/web:1.0` loaded.

```bash
lab status
lab images m17                      # load this module's pre-pulled images into kind
ls ~/lab/charts/fluent-bit-*.tgz
cp -r ~/lab/course/m17 ~/lab/work/ && cd ~/lab/work/m17
kubectl create namespace shop
kubectl create namespace logging
```

**Where logs come from.** A container writes to **stdout and stderr**; that's all the app does (the twelve-factor rule: treat logs as a stream, never manage log files yourself). The container runtime on the node writes that stream to a file. `kubectl logs` reads the file through the kubelet. When the Pod is deleted, the file goes too, so anything you want to keep must be shipped off the node by an agent.

## Exercise 1: One failing request among three replicas

**1.1 Three replicas and some traffic.**

```bash
cat 01-web.yaml
kubectl apply -f 01-web.yaml
kubectl -n shop rollout status deploy/web
kubectl -n shop run toolbox --image=docker.io/curlimages/curl:latest -- sleep infinity
kubectl -n shop wait --for=condition=Ready pod/toolbox --timeout=60s
kubectl -n shop exec toolbox -- sh -c 'for i in $(seq 30); do curl -s -o /dev/null http://web/api/info; done; curl -s -o /dev/null -w "%{http_code}\n" http://web/api/orders/4711'
```

**Expected** *(draft)*:

```
deployment "web" successfully rolled out
pod/toolbox created
pod/toolbox condition met
404
```

One request out of 31 failed. A user reports it: "order 4711 gave me an error". Which Pod served it?

**1.2 Search by label.** Predict first: `kubectl logs -l app=web | grep 4711`: will it find the line?

```bash
kubectl -n shop logs -l app=web | grep -c 'GET /api/info'
kubectl -n shop logs -l app=web --tail=-1 | grep -c 'GET /api/info'
kubectl -n shop logs -l app=web --tail=-1 --prefix | grep 4711
```

**Expected** *(draft)*:

```
30                 (or fewer: see below)
30
[pod/web-6c9f7d8b5d-x2k4p/web] INFO:     10.244.2.7:41234 - "GET /api/orders/4711 HTTP/1.1" 404 Not Found
```

With a selector, `kubectl logs` shows only the **last 10 lines per Pod** unless you pass `--tail=-1`. On a busy service the line you want is often older than that. `--prefix` names the Pod and container on each line. The access-log line shows the caller's IP (the toolbox Pod), the path and the status.

**1.3 Narrow down by time, follow live.**

```bash
kubectl -n shop logs -l app=web --since=2m --tail=-1 --timestamps | tail -3
kubectl -n shop logs -l app=web -f --max-log-requests=5 &
kubectl -n shop exec toolbox -- curl -s -o /dev/null http://web/api/orders/4712
sleep 2; kill %1
```

**Expected** *(draft)*: three lines with RFC 3339 timestamps, then the 4712 request appears live from one Pod. `--since` and `--since-time` cut by time; `-f` follows (a selector follows at most 5 Pods unless you raise `--max-log-requests`); `-c` picks a container in a multi-container Pod.

## Exercise 2: The logs of a container that crashed

**2.1 Break one replica's liveness.**

```bash
POD=$(kubectl -n shop get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
IP=$(kubectl -n shop get pod $POD -o jsonpath='{.status.podIP}')
kubectl -n shop exec toolbox -- curl -s -X POST http://$IP:8080/chaos/liveness; echo
sleep 20
kubectl -n shop get pod $POD
```

**Expected** *(draft)*:

```
{"status":"liveness broken"}
NAME                   READY   STATUS    RESTARTS      AGE
web-6c9f7d8b5d-x2k4p   1/1     Running   1 (8s ago)    6m
```

**2.2 Predict, then read.** The kubelet restarted the container. Where is the line that explains why?

```bash
kubectl -n shop logs $POD | grep -c CHAOS
kubectl -n shop logs $POD --previous | grep CHAOS
kubectl -n shop get events --field-selector involvedObject.name=$POD --sort-by=.lastTimestamp | tail -4
```

**Expected** *(draft)*:

```
0
CHAOS: liveness broken, /healthz now returns 500
Warning   Unhealthy   pod/web-…   Liveness probe failed: HTTP probe failed with statuscode: 500
Normal    Killing     pod/web-…   Container web failed liveness probe, will be restarted
Normal    Pulled      pod/web-…   Container image "localhost/web:1.0" already present on machine
Normal    Started     pod/web-…   Started container web
```

`kubectl logs` shows the **current** container, which knows nothing about the crash. `--previous` (`-p`) reads the one before; only one previous container is kept. **Events** tell the kubelet's side: the probe failed, the container was killed. Events are kept for about an hour, so they're for now, not for history.

## Exercise 3: Log files on the node

```bash
NODE=$(kubectl -n shop get pod $POD -o jsonpath='{.spec.nodeName}')
podman exec $NODE sh -c "ls /var/log/pods/ | grep shop_web; ls -l /var/log/pods/shop_${POD}_*/web/"
podman exec $NODE sh -c "ls -l /var/log/containers/ | grep $POD"
podman exec $NODE sh -c "tail -2 /var/log/pods/shop_${POD}_*/web/1.log"
podman exec $NODE sh -c "grep -iE 'containerLogMax' /var/lib/kubelet/config.yaml || echo 'not set: defaults 10Mi, 5 files'"
```

**Expected** *(draft)*:

```
shop_web-6c9f7d8b5d-x2k4p_3f1c…
-rw-r----- 1 root root  4512 Dec  9 10:12 0.log
-rw-r----- 1 root root  1820 Dec  9 10:14 1.log
lrwxrwxrwx 1 root root  …  web-6c9f7d8b5d-x2k4p_shop_web-<id>.log -> /var/log/pods/shop_web-…/web/1.log
2026-12-09T10:14:02.311Z stdout F INFO:     10.244.2.7:41240 - "GET /api/info HTTP/1.1" 200 OK
2026-12-09T10:14:05.120Z stdout F INFO:     10.244.2.1:52814 - "GET /healthz HTTP/1.1" 200 OK
not set: defaults 10Mi, 5 files
```

One directory per Pod, one per container, one file per restart (`0.log` is the crashed container you read with `--previous`). `/var/log/containers/` holds symlinks named `pod_namespace_container-id.log`: that's what a node agent reads, and the name alone tells it the namespace and Pod. Each line is in **CRI format**: timestamp, stream, `F` (full line) or `P` (partial), then the message. The kubelet **rotates** at `containerLogMaxSize` and keeps `containerLogMaxFiles`: a chatty container loses its oldest lines within minutes.

## Exercise 4: A node agent ships the logs

**4.1 The backend stand-in.**

```bash
cat 02-log-sink.yaml
kubectl apply -f 02-log-sink.yaml
kubectl -n logging rollout status deploy/log-sink
```

In production the backend is OCI Logging, OpenSearch or Loki. Here a second Fluent Bit receives records and prints each as one JSON line, so you can see exactly what an agent ships.

**4.2 Fluent Bit on every node.**

```bash
cat fluent-bit-values.yaml
helm install fluent-bit ~/lab/charts/fluent-bit-*.tgz -n logging -f fluent-bit-values.yaml --wait
kubectl -n logging get ds fluent-bit
kubectl get nodes --no-headers | wc -l
```

**Expected** *(draft)*:

```
NAME         DESIRED   CURRENT   READY   UP-TO-DATE   AVAILABLE   NODE SELECTOR   AGE
fluent-bit   4         4         4       4            4           <none>          30s
4
```

A **DaemonSet** (M6) puts one agent on every node, including the control plane thanks to the toleration. Each agent tails `/var/log/containers/*.log` on its own node, mounted from the host. Three stages: **input** (tail, CRI parser), **filter** (`kubernetes`: asks the API server for the Pod's labels and namespace), **output** (forward to the sink).

**4.3 The same request, enriched.**

```bash
kubectl -n shop exec toolbox -- curl -s -o /dev/null http://web/api/orders/4713
sleep 10
kubectl -n logging logs deploy/log-sink | grep 4713 | tail -1 | jq '{log, pod: .kubernetes.pod_name, ns: .kubernetes.namespace_name, node: .kubernetes.host, labels: .kubernetes.labels}'
```

**Expected** *(draft)*:

```json
{
  "log": "INFO:     10.244.2.7:41301 - \"GET /api/orders/4713 HTTP/1.1\" 404 Not Found",
  "pod": "web-6c9f7d8b5d-9m2qd",
  "ns": "shop",
  "node": "lab-worker2",
  "labels": {"app": "web", "pod-template-hash": "6c9f7d8b5d", "tier": "frontend"}
}
```

The line now carries its Pod, namespace, node and labels. A backend can search `labels.app=web AND log contains 4713` across every Pod that ever existed, including ones deleted long ago. That's what `kubectl logs` can't do.

**Predict:** you delete the Pod that served 4713. Can you still find the line? (In the sink: yes. With `kubectl logs`: no.)

**4.4 Structured logs.**

```bash
cat 03-json-logger.yaml
kubectl apply -f 03-json-logger.yaml
sleep 15
kubectl -n shop logs orders --tail=3
kubectl -n logging logs deploy/log-sink | grep '"orders"' | tail -20 | jq -c 'select(.level == "error") | {level, msg, order, pod: .kubernetes.pod_name}'
```

**Expected** *(draft)*:

```
{"level":"info","msg":"order placed","order":6}
{"level":"info","msg":"order placed","order":7}
{"level":"info","msg":"order placed","order":8}
{"level":"error","msg":"payment declined","order":5,"pod":"orders"}
```

The app writes JSON; `Merge_Log On` in the filter lifts its fields (`level`, `msg`, `order`) to the top of the record, so the backend can filter on `level == "error"` instead of grepping text. The web app's plain-text access log can only be searched as a string.

## Exercise 5: Logs, metrics and traces

No commands: a short discussion with the slide.

| Signal | Answers | Typical tools |
|---|---|---|
| Logs | what happened, in detail, for one request | Fluent Bit → OCI Logging, OpenSearch, Loki |
| Metrics | how much, how often, over time; alerting | Prometheus, OCI Monitoring (Metrics Server from M7 is only for autoscaling) |
| Traces | where the time went across services | OpenTelemetry → Jaeger, Tempo, OCI APM |

Start from a metric alert ("error rate up"), jump to traces to find the slow or failing service, then to logs for the exact request. OpenTelemetry collects all three with one agent.

## Exercise 6: The same pattern on OKE with OCI Logging

> *(decision B, Asad 4 Dec: instructor demo, then each student runs the search for their own namespace. Needs the IAM in handoff/iam/oci-logging-m17-policy.txt.)*

On OKE the agent is the **Oracle Cloud Agent** on each worker node, configured by an OCI Logging **agent configuration** that tails `/var/log/containers/*.log` into a custom log. The instructor shows:

1. **Observability & Management → Logging → Logs**, compartment **oke-lab**: the log group and custom log for the class cluster.
2. **Log Explorer** (or **Search**) with a query on your namespace, for example `search "<compartment>/<log group>/<log>" | where data.kubernetes.namespace_name = 'student07' | sort by datetime desc`.
3. The same request ID found there after the Pod that served it was deleted.

Then run the same search yourself (the instructor gives you the log's path):

```bash
oci logging-search search-logs --time-start "$(date -u -d '-15 min' +%FT%TZ)" --time-end "$(date -u +%FT%TZ)" \
  --search-query "search \"<compartment-ocid>/<log-group-ocid>/<log-ocid>\" | where data.message = '*4711*'"
```

## Break-fix challenge

```bash
helm upgrade fluent-bit ~/lab/charts/fluent-bit-*.tgz -n logging -f fluent-bit-values.yaml \
  --set-string 'config.outputs=[OUTPUT]
    Name forward
    Match kube.*
    Host log-sink.loging.svc
    Port 24224'
```

**Symptom:** new requests (`curl …/api/orders/4799`) never show up in the sink, although every Fluent Bit Pod is Running. Find out why, and fix it.

<details><summary>Hint</summary>

The agents say what's wrong: `kubectl -n logging logs ds/fluent-bit --tail=20`. What does the output section point at?

</details>

<details><summary>Answer</summary>

*(draft)*

```
[error] [output:forward:forward.0] no upstream connections available
[error] [net] getaddrinfo(host='log-sink.loging.svc', err=4): Domain name not found
[ warn] [engine] failed to flush chunk '1-…', retry in 9 seconds
```

`loging` is misspelled, so the agents can't resolve the sink. Fluent Bit buffers and retries (up to `Mem_Buf_Limit`), so nothing is lost yet, but nothing arrives either: a broken log pipeline looks healthy from `kubectl get pods`. Fix: `helm upgrade fluent-bit ~/lab/charts/fluent-bit-*.tgz -n logging -f fluent-bit-values.yaml`. The buffered records arrive within seconds, including 4799.

</details>

## Clean-up

```bash
helm uninstall fluent-bit -n logging --wait
kubectl delete namespace logging shop
```

**Expected** *(draft)*: both namespaces deleted in about 30 seconds. `localhost/web:1.0` stays in kind.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `grep` over `kubectl logs -l …` finds nothing | only 10 lines per Pod with a selector | add `--tail=-1` |
| `error: you are attempting to follow 6 log streams` | `-f` with a selector follows at most 5 | `--max-log-requests=10` |
| `previous terminated container "web" … not found` | the container never restarted, or was restarted twice and the oldest is gone | check `RESTARTS`; only one previous container is kept |
| DaemonSet shows fewer Pods than nodes | no toleration for the control-plane taint | `tolerations: [{operator: Exists}]` in the values |
| Sink shows nothing | agent can't reach it, or the `logging` namespace is excluded and you looked for the sink's own lines | `kubectl -n logging logs ds/fluent-bit`; look for other namespaces' lines |
| The sink fills with its own lines | the `Exclude_Path` for `*_logging_*` is missing | restore `fluent-bit-values.yaml` |
