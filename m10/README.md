# M10 · Istio: architecture, traffic management, resilience and mTLS

Outline topics 3.3 to 3.5. You install Istio's control plane on kind, put the web tier into the mesh, shift traffic between versions, inject delays and watch timeouts fire, lock the namespace down to mutual TLS, and allow exactly one caller.

**Time:** about 2 hours.

**You need:** the baseline (kind cluster, `localhost/web:1.0` and `1.1` in kind). Behind? `lab start m10`. `istioctl` 1.30.4 is on the VM; the class OKE cluster runs the same Istio version as an OKE add-on.

> **DRAFT, not yet tested on a lab VM.** Blocks marked **Expected (draft)** describe what should happen; the test run replaces them with real output.

## Before you start

**Starting state:** kind cluster `lab`, no `istio-system` namespace.

```bash
lab status
lab images m10                      # load this module's pre-pulled images into kind (1-3 min)
istioctl version --remote=false
kubectl get ns istio-system 2>/dev/null || echo "no Istio yet"
cp -r ~/lab/course/m10 ~/lab/work/ && cd ~/lab/work/m10
```

**The idea in one paragraph.** A service mesh moves networking concerns (routing, retries, timeouts, encryption, identity, telemetry) out of the application and into a proxy (Envoy) next to every Pod. **istiod** is the control plane: it watches Kubernetes and Istio objects, turns them into Envoy configuration and pushes it to every proxy (xDS), and it is the certificate authority that gives every workload an identity (SPIFFE ID from its ServiceAccount). The proxies are the data plane: all traffic in and out of a Pod goes through them.

## Exercise 1: Install the control plane

```bash
istioctl x precheck
istioctl install --set profile=minimal --set meshConfig.accessLogFile=/dev/stdout -y
kubectl -n istio-system get deploy,pods
kubectl get crd | grep -c istio.io
```

**Expected (draft):** precheck reports no issues. `profile=minimal` installs only **istiod** (no ingress gateway: north-south was M9). One `istiod` Pod Running, and about a dozen CRDs (`virtualservices`, `destinationrules`, `peerauthentications`, `authorizationpolicies` …). The access-log setting makes every proxy log each request to its stdout.

## Exercise 2: Join the mesh (3.3)

```bash
cat 01-mesh-app.yaml | head -8
kubectl apply -f 01-mesh-app.yaml
kubectl -n mesh rollout status deploy/web-v1 && kubectl -n mesh rollout status deploy/web-v2 && kubectl -n mesh rollout status deploy/client
kubectl -n mesh get pods
POD=$(kubectl -n mesh get pod -l app=web,version=v1 -o name | head -1)
kubectl -n mesh get $POD -o jsonpath='{range .spec.initContainers[*]}{.name} restartPolicy={.restartPolicy}{"\n"}{end}'
```

**Expected (draft):** every Pod shows `2/2`. The namespace label `istio-injection=enabled` made a **mutating admission webhook** (from istiod) add two init containers: `istio-init`-style traffic redirection setup and `istio-proxy` with `restartPolicy=Always`, a **native sidecar** (M2) that starts before the app and stops after it.

```bash
istioctl proxy-status
istioctl proxy-config clusters -n mesh $POD | grep web.mesh
istioctl proxy-config endpoints -n mesh $POD --cluster "outbound|80||web.mesh.svc.cluster.local"
```

**Expected (draft):** `proxy-status` lists 5 proxies, all `SYNCED` with istiod. Each proxy knows the `web` Service as an Envoy **cluster** and its 4 Pod IPs as **endpoints**: the client-side proxy load-balances itself instead of relying on kube-proxy.

**2.1 Call it from inside the mesh.**

```bash
C="kubectl -n mesh exec deploy/client -c curl --"
$C curl -s web/api/info | grep -o '"title":"[^"]*"'
kubectl -n mesh logs deploy/web-v1 -c istio-proxy --tail=2
```

**Expected (draft):** `web v1` or `web v2` (about half each: plain round-robin over 4 Pods). The `istio-proxy` log shows an access-log line per request with method, path, status `200`, upstream and duration.

## Exercise 3: Traffic management (3.4)

```bash
cat 02-traffic.yaml
kubectl apply -f 02-traffic.yaml
for i in $(seq 100); do $C curl -s web/api/info | grep -o '"title":"[^"]*"'; done | sort | uniq -c
for i in $(seq 10); do $C curl -s -H 'x-version: v2' web/api/info | grep -o '"title":"[^"]*"'; done | sort | uniq -c
istioctl proxy-config routes -n mesh deploy/client --name 80 -o json | jq '.[0].virtualHosts[] | select(.name|startswith("web.mesh")) | .routes[].route.weightedClusters?.clusters[]? | {name, weight}'
```

**Expected (draft):** about 80 `web v1` and 20 `web v2`; with the header, 10 × `web v2`. The route dump shows the client's Envoy holding the 80/20 split itself. A **DestinationRule** defines *what* the destinations are (subsets, load balancing, connection pools, TLS); a **VirtualService** defines *how* requests are routed to them.

**Why it matters:** this is a canary that doesn't depend on replica counts and can target internal users by header, the same idea as Gateway API weights in M9, but for east-west traffic between services. Istio also accepts Gateway API `HTTPRoute`s for mesh traffic.

## Exercise 4: Resilience: timeouts, faults, retries (3.4)

**4.1 Inject delay, enforce a timeout.**

```bash
cat 03-resilience.yaml
kubectl apply -f 03-resilience.yaml
for i in $(seq 20); do $C curl -s -o /dev/null -w '%{http_code} %{time_total}s\n' web/api/info; done | sort | uniq -c | sort -rn | head
```

**Expected (draft):** about half `200` in a few milliseconds, half `504` after about 1.0 s (`upstream request timeout`). The **client's** proxy injected the 2 s delay and also enforced the 1 s timeout; the app never knew.

**4.2 Abort instead of delay, then retry.**

```bash
kubectl -n mesh patch virtualservice web --type=json -p '[
  {"op":"replace","path":"/spec/http/0/fault","value":{"abort":{"percentage":{"value":50},"httpStatus":503}}},
  {"op":"remove","path":"/spec/http/0/timeout"}]'
for i in $(seq 40); do $C curl -s -o /dev/null -w '%{http_code}\n' web/api/info; done | sort | uniq -c
kubectl -n mesh patch virtualservice web --type=json -p '[{"op":"add","path":"/spec/http/0/retries","value":{"attempts":3,"retryOn":"5xx"}}]'
for i in $(seq 40); do $C curl -s -o /dev/null -w '%{http_code}\n' web/api/info; done | sort | uniq -c
```

**Expected (draft):** about 20 × `503` without retries. With retries, still some `503`s. Fault injection happens **before** the retry logic in the same proxy, so injected aborts aren't retried away. Retries do help with real upstream failures. Be careful in production: retries multiply load on a struggling service; pair them with timeouts and outlier detection (circuit breaking: eject an endpoint after N consecutive 5xx).

```bash
kubectl apply -f 02-traffic.yaml            # back to the 80/20 routes, no faults
```

## Exercise 5: mTLS and authorization (3.5)

**5.1 Who is talking to whom.**

```bash
istioctl proxy-config secret -n mesh deploy/client -o json | jq -r '.dynamicActiveSecrets[0].secret.tlsCertificate.certificateChain.inlineBytes' | base64 -d | openssl x509 -noout -subject -ext subjectAltName -dates
```

**Expected (draft):** a certificate whose SAN is `URI:spiffe://cluster.local/ns/mesh/sa/client`, valid for 24 hours. istiod issues it; the proxy rotates it automatically. The identity comes from the **ServiceAccount**, not from an IP address.

**5.2 A caller from outside the mesh, before and after STRICT.**

```bash
kubectl run outsider --image=docker.io/curlimages/curl:latest --restart=Never -- sleep 3600
kubectl wait --for=condition=Ready pod/outsider
kubectl exec outsider -- curl -s -o /dev/null -w '%{http_code}\n' web.mesh/api/info
kubectl apply -f 04-security.yaml
sleep 5
kubectl exec outsider -- curl -s -o /dev/null -w '%{http_code}\n' --max-time 3 web.mesh/api/info
$C curl -s -o /dev/null -w '%{http_code}\n' web/api/info
$C curl -s -o /dev/null -w '%{http_code}\n' -X POST web/api/info
```

**Expected (draft):**

| Caller | Before | After |
|---|---|---|
| `outsider` (default namespace, no sidecar) | `200`: PERMISSIVE accepts plain text | `000`: connection reset, STRICT refuses plain text |
| `client` GET (mesh, SA `client`) | `200` | `200` |
| `client` POST | `405` from the app | `403`: `RBAC: access denied` from the proxy |

**Why it matters:** **PeerAuthentication** decides *how* peers must connect (mTLS required or optional); **AuthorizationPolicy** decides *who* may do *what*, based on the verified identity. Together they give zero-trust between services without touching application code: the policy names a ServiceAccount, never an IP.

## Break-fix challenge

```bash
kubectl -n mesh patch virtualservice web --type=json -p '[{"op":"replace","path":"/spec/http/1/route/1/destination/subset","value":"v3"}]'
for i in $(seq 20); do $C curl -s -o /dev/null -w '%{http_code}\n' web/api/info; done | sort | uniq -c
```

About a fifth of requests fail. Find the cause with **`istioctl analyze -n mesh`** and the client proxy's access log, then fix it.

<details><summary>Hint, then the fix</summary>

`istioctl analyze -n mesh` reports `Error [IST0101] Referenced host+subset in destinationrule not found: "web.mesh.svc.cluster.local+v3"`. The access log shows `503` with response flag `NR` (no route configured) for those requests. The VirtualService points at a subset the DestinationRule doesn't define. Fix: `kubectl apply -f 02-traffic.yaml`. Run `istioctl analyze` before every apply in real clusters; it catches most Istio misconfigurations.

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

**Expected (draft):** `0` Istio CRDs and no Istio webhooks. A leftover injection webhook would add sidecars to Pods in later modules.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Pods `1/1` in `mesh` | namespace created before istiod was ready, or label missing | `kubectl get ns mesh --show-labels`; `kubectl -n mesh rollout restart deploy` |
| `istioctl install` hangs at `Istiod` | Istio images not pre-pulled | `kubectl -n istio-system describe pod`; tell the instructor |
| `proxy-status` shows `STALE` | istiod restarting or overloaded | wait; `kubectl -n istio-system logs deploy/istiod --tail=20` |
| `503` with `UH` in the access log | no healthy endpoints in that subset | `kubectl -n mesh get pods -l version=v2` |
| `503` with `NR` | route points at a missing subset or host | `istioctl analyze -n mesh` |
| `403 RBAC: access denied` | AuthorizationPolicy doesn't allow this identity/method | `kubectl -n mesh get authorizationpolicy -o yaml` |
| `outsider` still gets `200` after STRICT | policy not applied yet (a few seconds) | wait 10 s and retry |
| Later modules' Pods get sidecars | Istio not fully removed | `istioctl uninstall --purge -y`; delete leftover webhooks |
