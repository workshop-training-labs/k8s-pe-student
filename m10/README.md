# M10 · Istio: architecture, traffic management, resilience and mTLS

Outline topics 3.3 to 3.5. You install Istio's control plane on kind, put the web tier into the mesh, shift traffic between versions, make calls time out and fail on purpose, lock the namespace down to mutual TLS, and allow exactly one caller.

**Time:** about 2 hours.

Key terms: [GLOSSARY.md#m10](../GLOSSARY.md#m10)

**You need:** the baseline (kind cluster, `localhost/web:1.0` and `1.1` in kind). Behind? `lab start m10`. `istioctl` 1.30.4 is on the VM; the class OKE cluster runs the same Istio version as an OKE add-on.

## Before you start

**Starting state:** kind cluster `lab`, no `istio-system` namespace.

```bash
lab status
lab start m10                       # makes sure localhost/web:1.0 and 1.1 are current and in kind
lab images m10                      # loads Istio's two images into kind (about 1 minute)
istioctl version --remote=false
kubectl get ns istio-system 2>/dev/null || echo "no Istio yet"
cp -r ~/lab/course/m10 ~/lab/work/ && cd ~/lab/work/m10
```

**Expected:** `Loading 2 images for m10 into kind cluster 'lab'...`, `client version: 1.30.4`, `no Istio yet`.

**The idea in one paragraph.** A service mesh moves networking concerns (routing, retries, timeouts, encryption, identity, telemetry) out of the application and into a proxy (Envoy) next to every Pod. **istiod** is the control plane: it watches Kubernetes and Istio objects, turns them into Envoy configuration and pushes it to every proxy (the **xDS** APIs), and it is the certificate authority that gives every workload an identity (a SPIFFE ID derived from its ServiceAccount). The proxies are the data plane: all traffic in and out of a Pod goes through them.

## Exercise 1: Install the control plane

```bash
istioctl x precheck
istioctl install --set profile=minimal --set meshConfig.accessLogFile=/dev/stdout -y
kubectl -n istio-system get deploy,pods
kubectl -n istio-system get deploy istiod -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
kubectl get crd | grep -c istio.io
```

**Expected** (about 10 seconds):

```
✔ No issues found when checking the cluster. Istio is safe to install or upgrade!
✔ Istiod installed 🧠
✔ Installation complete
NAME                     READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/istiod   1/1     1            1           8s
NAME                          READY   STATUS    RESTARTS   AGE
pod/istiod-7f8b47b45b-m4nv9   1/1     Running   0          8s
registry.istio.io/release/pilot:1.30.4
15
```

`profile=minimal` installs only **istiod**: no ingress gateway, because north-south traffic was M9. Istio's images come from `registry.istio.io/release` (not Docker Hub). The 15 CRDs include `virtualservices`, `destinationrules`, `peerauthentications` and `authorizationpolicies`. The access-log setting makes every proxy log each request to its stdout.

## Exercise 2: Join the mesh (3.3)

```bash
head -8 01-mesh-app.yaml
kubectl apply -f 01-mesh-app.yaml
kubectl -n mesh rollout status deploy/web-v1 && kubectl -n mesh rollout status deploy/web-v2 && kubectl -n mesh rollout status deploy/client
kubectl -n mesh get pods
POD=$(kubectl -n mesh get pod -l app=web,version=v1 -o name | head -1)
kubectl -n mesh get $POD -o jsonpath='{range .spec.initContainers[*]}{.name} restartPolicy={.restartPolicy}{"\n"}{end}'
```

**Expected** (about 6 seconds): every Pod shows `2/2`:

```
NAME                      READY   STATUS    RESTARTS   AGE
client-7bdb4b7fd6-24vwz   2/2     Running   0          6s
web-v1-8447d9596f-2vwvd   2/2     Running   0          6s
...
istio-init restartPolicy=
istio-proxy restartPolicy=Always
```

The namespace label `istio-injection=enabled` made a **mutating admission webhook** (from istiod) add two init containers to every Pod: `istio-init` sets up the iptables rules that redirect the Pod's traffic through the proxy, and `istio-proxy` with `restartPolicy=Always` is the proxy itself, a **native sidecar** (M2): it starts before the app and stops after it.

```bash
istioctl proxy-status
istioctl proxy-config clusters -n mesh $POD | grep web.mesh
istioctl proxy-config endpoints -n mesh $POD --cluster "outbound|80||web.mesh.svc.cluster.local"
```

**Expected:**

```
NAME                           CLUSTER      ISTIOD                    VERSION   SUBSCRIBED TYPES
client-7bdb4b7fd6-24vwz.mesh   Kubernetes   istiod-7f8b47b45b-m4nv9   1.30.4    4 (CDS,LDS,EDS,RDS)
web-v1-8447d9596f-2vwvd.mesh   Kubernetes   istiod-7f8b47b45b-m4nv9   1.30.4    4 (CDS,LDS,EDS,RDS)
... (5 proxies)
web.mesh.svc.cluster.local   80   -   outbound   EDS
ENDPOINT              STATUS      OUTLIER CHECK     CLUSTER
10.244.1.92:8080      HEALTHY     OK                outbound|80||web.mesh.svc.cluster.local
... (4 endpoints)
```

Each proxy subscribes to four xDS types from istiod: clusters (CDS), listeners (LDS), endpoints (EDS) and routes (RDS). Every proxy knows the `web` Service as an Envoy **cluster** and its 4 Pod IPs as **endpoints**: the caller's proxy picks the Pod itself, instead of kube-proxy's random rules from M9.

**2.1 Call it from inside the mesh.**

```bash
C="kubectl -n mesh exec deploy/client -c curl --"
for i in 1 2 3 4 5 6; do $C curl -s web/api/info | grep -o '"title":"[^"]*"'; done | sort | uniq -c
kubectl -n mesh logs -l app=web,version=v1 -c istio-proxy --tail=20 | grep 'GET /api/info' | tail -1
```

**Expected:** about half each, `3 "title":"web v1"` and `3 "title":"web v2"` (round-robin over 4 Pods), and an access-log line from the server's proxy (`-l` reads both v1 Pods; `deploy/web-v1` would read only one, which may have had no request):

```
[2026-12-03T23:13:08.195Z] "GET /api/info HTTP/1.1" 200 - via_upstream - "-" 0 284 18 17 "-" "curl/8.23.0" "23a6…" "web" "10.244.2.125:8080" inbound|8080|| …
```

Method, path, status `200`, response flags (`-`: none), bytes, total and upstream time in ms (18 and 17), and the Pod that answered. You'll read these flags in Exercise 4.

## Exercise 3: Traffic management (3.4)

```bash
cat 02-traffic.yaml
kubectl apply -f 02-traffic.yaml
for i in $(seq 100); do $C curl -s web/api/info | grep -o '"title":"[^"]*"'; done | sort | uniq -c
for i in $(seq 10); do $C curl -s -H 'x-version: v2' web/api/info | grep -o '"title":"[^"]*"'; done | sort | uniq -c
istioctl proxy-config routes -n mesh deploy/client --name 80 -o json | jq '.[0].virtualHosts[] | select(.name|startswith("web.mesh")) | .routes[].route.weightedClusters?.clusters[]? | {name, weight}'
```

**Expected** (100 requests in about 8 seconds):

```
     82 "title":"web v1"
     18 "title":"web v2"
     10 "title":"web v2"
{ "name": "outbound|80|v1|web.mesh.svc.cluster.local", "weight": 80 }
{ "name": "outbound|80|v2|web.mesh.svc.cluster.local", "weight": 20 }
```

The client's own proxy holds the 80/20 split. A **DestinationRule** defines *what* the destinations are (subsets by label, load balancing, connection pools, TLS); a **VirtualService** defines *how* requests are routed to them (matches, weights, timeouts, faults, retries).

**Why it matters:** this is a canary that doesn't depend on replica counts and can target internal users by header, the same idea as the Gateway API weights in M9, but for east-west traffic between services. Istio also accepts Gateway API `HTTPRoute`s for mesh traffic.

## Exercise 4: Resilience: timeouts, faults, retries (3.4)

**4.1 A timeout cuts a slow upstream.** The web app answers late when asked: `/api/info?delay=2` takes 2 seconds.

```bash
cat 03-resilience.yaml
kubectl apply -f 03-resilience.yaml
for d in 0.5 2; do $C curl -s -o /dev/null -w "delay=$d: %{http_code} after %{time_total}s\n" "web/api/info?delay=$d"; done
kubectl -n mesh logs deploy/client -c istio-proxy --tail=10 | grep ' 504 UT'
```

**Expected:**

```
delay=0.5: 200 after 0.508337s
delay=2: 504 after 1.001448s
[…] "GET /api/info?delay=2 HTTP/1.1" 504 UT response_timeout - "-" 0 24 999 - …
```

(If the log line isn't there yet, run the command again: Envoy writes its access log about once a second.) The **client's** proxy gave up after 1 second and answered `504` itself; the response flag `UT` means upstream timeout. Without the timeout, the caller would wait as long as the slowest Pod.

**4.2 Inject a delay.** Fault injection tests how callers cope with a slow dependency, without touching the dependency:

```bash
kubectl -n mesh patch virtualservice web --type=json -p '[{"op":"add","path":"/spec/http/0/fault","value":{"delay":{"percentage":{"value":50},"fixedDelay":"2s"}}}]'
for i in $(seq 20); do $C curl -s -o /dev/null -w '%{http_code} %{time_total}\n' web/api/info; done | awk '{print $1, "after", substr($2,1,3) "s"}' | sort | uniq -c
```

**Expected:**

```
     13 200 after 0.0s
      7 200 after 2.0s
```

About half the requests waited 2 seconds, and **all** returned `200`, even though the route still has `timeout: 1s`. The proxy injects the delay before it forwards the request; the timeout only counts the wait for the upstream, which was quick. The access log marks them `DI` (delay injected). To test your caller's own timeouts, inject the delay; to test the mesh's timeout, you need a slow upstream, as in 4.1.

**4.3 Abort instead of delay, then retry.**

```bash
kubectl -n mesh patch virtualservice web --type=json -p '[
  {"op":"replace","path":"/spec/http/0/fault","value":{"abort":{"percentage":{"value":50},"httpStatus":503}}}]'
for i in $(seq 40); do $C curl -s -o /dev/null -w '%{http_code}\n' web/api/info; done | sort | uniq -c
kubectl -n mesh patch virtualservice web --type=json -p '[{"op":"add","path":"/spec/http/0/retries","value":{"attempts":3,"retryOn":"5xx"}}]'
for i in $(seq 40); do $C curl -s -o /dev/null -w '%{http_code}\n' web/api/info; done | sort | uniq -c
kubectl -n mesh logs deploy/client -c istio-proxy --tail=40 | grep ' 503 ' | tail -1
```

**Expected:** about half `503` both times (measured: 18 of 40, then 23 of 40), and a log line with `503 FI fault_filter_abort`. Injected aborts happen in the caller's proxy **before** the retry logic, so retries can't hide them. Retries do help with real upstream failures. In production, retries multiply the load on a struggling service: pair them with timeouts and outlier detection (circuit breaking: eject an endpoint after N consecutive 5xx).

```bash
kubectl apply -f 02-traffic.yaml            # back to the 80/20 routes, no faults
```

## Exercise 5: mTLS and authorization (3.5)

**5.1 Who is talking to whom.**

```bash
istioctl proxy-config secret -n mesh deploy/client -o json | jq -r '.dynamicActiveSecrets[0].secret.tlsCertificate.certificateChain.inlineBytes' | base64 -d | openssl x509 -noout -subject -ext subjectAltName -dates
```

**Expected:**

```
subject=
X509v3 Subject Alternative Name: critical
    URI:spiffe://cluster.local/ns/mesh/sa/client
notBefore=Dec  3 23:10:57 2026 GMT
notAfter=Dec  4 23:12:57 2026 GMT
```

A certificate with an empty subject and one SAN, the **SPIFFE ID** `spiffe://cluster.local/ns/mesh/sa/client`, valid for 24 hours. istiod issues it, and the proxy rotates it automatically. The identity comes from the **ServiceAccount**, not from an IP address.

**5.2 A caller from outside the mesh, before and after STRICT.**

```bash
kubectl run outsider --image=docker.io/curlimages/curl:latest --image-pull-policy=IfNotPresent --restart=Never -- sleep 3600
kubectl wait --for=condition=Ready pod/outsider
kubectl exec outsider -- curl -s -o /dev/null -w '%{http_code}\n' web.mesh/api/info
$C curl -s -o /dev/null -w '%{http_code}\n' -X POST web/api/info
kubectl apply -f 04-security.yaml
sleep 10                            # the policies need a few seconds to reach every proxy
kubectl exec outsider -- curl -s -o /dev/null -w '%{http_code}\n' --max-time 3 web.mesh/api/info
$C curl -s -o /dev/null -w '%{http_code}\n' web/api/info
$C curl -s -X POST web/api/info; echo
```

**Expected:**

| Caller | Before `04-security.yaml` | After |
|---|---|---|
| `outsider` (namespace `default`, no sidecar) | `200`: PERMISSIVE accepts plain text | `000` and `command terminated with exit code 56`: STRICT resets plain-text connections |
| `client` GET (in the mesh, SA `client`) | `200` | `200` |
| `client` POST | `405` from the app (it has no POST) | `RBAC: access denied` (`403`) from web's proxy: the app never sees it |

**Why it matters:** **PeerAuthentication** decides *how* peers must connect (mTLS required or optional); **AuthorizationPolicy** decides *who* may do *what*, based on the verified identity. Together they give zero-trust between services without touching application code: the policy names a ServiceAccount, never an IP.

**Going further:** [mesh-map.md](mesh-map.md) follows one call from `client` to a web Pod through both sidecars, with the YAML line behind each box. It also explains what a mesh is for, compares istiod with the Envoy data plane and with M9's Envoy Gateway, and lists the commands that reach v1 and v2.

## Break-fix challenge

```bash
kubectl -n mesh patch virtualservice web --type=json -p '[{"op":"replace","path":"/spec/http/1/route/1/destination/subset","value":"v3"}]'
for i in $(seq 20); do $C curl -s -o /dev/null -w '%{http_code}\n' web/api/info; done | sort | uniq -c
```

Some requests fail (measured: 15 × `200`, 5 × `503`). Find the cause with **`istioctl analyze -n mesh`** and the client proxy's access log, then fix it.

<details><summary>Hint, then the fix</summary>

`istioctl analyze -n mesh` reports `Error [IST0101] (VirtualService mesh/web) Referenced host+subset in destinationrule not found: "web.mesh.svc.cluster.local+v3"`. The client's access log shows the failures as `503 NC cluster_not_found`: the 20% share goes to an Envoy cluster for subset `v3` that doesn't exist, because the DestinationRule only defines `v1` and `v2`. Fix: `kubectl apply -f 02-traffic.yaml`; the next 20 requests are all `200`. Run `istioctl analyze` before every apply in real clusters: it catches most Istio misconfigurations.

</details>

## Clean-up

Istio is a heavy component: remove it completely.

```bash
kubectl delete pod outsider --ignore-not-found
kubectl delete -f 04-security.yaml -f 02-traffic.yaml -f 01-mesh-app.yaml --ignore-not-found
istioctl uninstall --purge -y
kubectl delete ns istio-system
kubectl get crd | grep -c istio.io
kubectl get mutatingwebhookconfigurations,validatingwebhookconfigurations | grep -i istio || echo "no Istio webhooks left"
```

**Expected** (about 80 seconds): `0` Istio CRDs and `no Istio webhooks left`. A leftover injection webhook would add sidecars to Pods in later modules.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Pods `1/1` in `mesh` | namespace created before istiod was ready, or label missing | `kubectl get ns mesh --show-labels`; `kubectl -n mesh rollout restart deploy` |
| `istioctl install` slow at `Istiod` | Istio images not loaded into kind | `lab images m10`; `kubectl -n istio-system describe pod` |
| `proxy-status` lists fewer than 5 proxies | Pods still starting, or not injected | `kubectl -n mesh get pods` (all `2/2`?) |
| `?delay=2` answers `200` after 2 s | app image from before 4 Dec 2026, or no timeout on the route | `lab start m10` and `kubectl -n mesh rollout restart deploy`; `kubectl -n mesh get vs web -o yaml` |
| `503` with `UH` in the access log | no healthy endpoints in that subset | `kubectl -n mesh get pods -l version=v2` |
| `503` with `NC` or `NR` | route points at a missing subset or host | `istioctl analyze -n mesh` |
| `403 RBAC: access denied` | AuthorizationPolicy doesn't allow this identity or method | `kubectl -n mesh get authorizationpolicy -o yaml` |
| `outsider` still gets `200` after STRICT | policy not applied yet (a few seconds) | wait 10 s and retry |
| `client` POST still gets `405` after `04-security.yaml` | the AuthorizationPolicy hasn't reached web's proxies yet (it can take longer than the PeerAuthentication) | wait 10 s and retry |
| Later modules' Pods get sidecars | Istio not fully removed | `istioctl uninstall --purge -y`; delete leftover webhooks |
