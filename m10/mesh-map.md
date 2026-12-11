# M10: from YAML to the mesh, box by box

This page follows one call from the `client` Pod to a `web` Pod inside the mesh. It shows which line of `01-mesh-app.yaml`, `02-traffic.yaml`, `03-resilience.yaml` and `04-security.yaml` creates or changes each box. Read it with the [M10 guide](README.md) open. Names and IPs are examples from the guide's Expected output; your Pod hashes and IPs will differ. It's the mesh counterpart of the [M9 gateway map](../m9/gateway-map.md).

**The big difference from M9:** in M9 there was **one** Envoy at the edge of the cluster (north-south traffic). In M10 there are **two Envoys on every call**, one inside each Pod (east-west traffic between services). The **caller's** Envoy makes the routing decision, and the **receiver's** Envoy enforces security.

---

## What Istio is used for

Istio handles the *network problems between your own services* the same way for every service, without changing application code. Once an app is split into many services, every call between them needs the same things: encryption, identity checks, retries, timeouts, safe rollouts, and metrics. Without a mesh, every team builds these into every app, in every language. With Istio, a proxy next to each app does them, and you configure them centrally with YAML.

| Need | Without a mesh | With Istio | Seen in M10 |
|---|---|---|---|
| **Encrypt service-to-service traffic** | Each app manages TLS certificates itself | **mTLS everywhere**; istiod issues 24-hour certificates and rotates them automatically | Ex 5.1 certificate, Ex 5.2 `STRICT` |
| **Know who is calling** | Trust IP addresses, which change all the time in Kubernetes | Every Pod gets a **cryptographic identity** from its ServiceAccount (`spiffe://cluster.local/ns/mesh/sa/client`) | Ex 5.1 |
| **Allow only the right callers** | Code in each app, or NetworkPolicy (IPs and ports only, no HTTP methods) | **AuthorizationPolicy**: "only `client`, only GET" | Ex 5.2: POST gets `403` |
| **Safe releases** | Canary split = replica ratio | **Weights and header rules** independent of replicas | Ex 3: 80/20, `x-version: v2` |
| **Resilience** | Retry and timeout libraries per language | **Timeouts, retries, circuit breaking** as config | Ex 4.1, 4.3 |
| **Test failures** | Break real services | **Fault injection**: delays and errors on purpose | Ex 4.2, 4.3 |
| **Observability** | Each app logs differently | The **same access logs, metrics and traces** for every call | Ex 2.1 log line; the `UT`, `FI`, `NC` flags |

**Typical users:** regulated industries such as banking and healthcare ("all internal traffic encrypted, every caller authenticated", which is zero trust), platform teams running hundreds of microservices, and companies doing frequent canary releases.

**When it isn't worth it:** a few services, one language, or a team that can't take on the operational cost. Istio adds a proxy to every Pod (CPU, memory and a little latency on each hop), plus another control plane to upgrade. Ambient mode reduces the per-Pod cost by moving the proxy out of the Pod.

### An assistant for outgoing calls, a bodyguard at the door

Every Pod in the mesh gets an Envoy sidecar that handles all of its calls, in both directions. The app just talks plain HTTP to it.

**Going out (the caller's sidecar, port 15001): the assistant who places calls for you.**
- "Call `web`" → it decides *which* web: 80% v1, 20% v2, or always v2 for testers.
- It shows **your ID card** (the client certificate) and uses an **armoured car** (mTLS).
- If the other side is too slow, it **hangs up after 1 second** (`504 UT`). If the call fails, it **retries**.
- It **logs** every call.

**Coming in (the receiver's sidecar, port 15006): the bodyguard at the door.**
- **Checks ID**: no valid mesh certificate → the connection is dropped (`outsider` gets `000` under STRICT).
- **Checks the guest list**: is it `sa/client`, and is it a GET? Otherwise `403 RBAC: access denied`.
- Only then does it let the request through to the app on `localhost:8080`. **The app never sees rejected visitors.**

The app doesn't know either of them exists. Security and traffic rules live in the platform, not in every team's code.

---

## 1. The diagram

Read it top to bottom, then left to right. `[01]` to `[04]` show which file creates or changes each box.

```
ISTIO'S CONTROL PLANE (istiod; not the Kubernetes control plane)
+----------------------------------------------------------------------------------------------+
| Deployment istiod (namespace istio-system)  image pilot:1.30.4   (istioctl install, Ex 1)    |
| Service istiod :15012 = xDS + certificates (TLS)   :15017 = injection webhook                |
| watches: Services, EndpointSlices, Pods [01]   DestinationRule, VirtualService [02][03]      |
|          PeerAuthentication, AuthorizationPolicy [04]                                        |
| does:    injects sidecars [01 label]  pushes xDS (CDS, LDS, EDS, RDS)  issues SPIFFE certs   |
+----------------------------------------------------------------------------------------------+
                    | xDS + cert (SDS)                                        | xDS + cert (SDS)
                    v                                                        v
+----------------------------------------------------+               +--------------------------------------------------+
| Pod client-<hash>   ServiceAccount client  [01]    |               | Pod web-v1-<hash> or web-v2-<hash>   [01]        |
|                                                    |               | ServiceAccount web                               |
| curl container                                     |               |                                                  |
|   curl web/api/info                                |               | istio-proxy (Envoy) :15006 in                    |
|       |                                            |               |   checks mTLS: STRICT           [04] PeerAuth    |
|       v  iptables (set up by istio-init)           |               |   checks caller identity + method                |
| istio-proxy (Envoy, native sidecar) :15001 out     |               |      sa/client, GET only        [04] AuthzPolicy |
|   route web.mesh:80          [02] VirtualService   |  == mTLS ==>  |   else 403 RBAC: access denied                   |
|    rule 0 x-version: v2 -> subset v2               |               |       |                                          |
|    rule 1 80% v1 / 20% v2 (first match wins)       |               |       v  localhost                               |
|   cluster outbound|80|v1|web.mesh...  [02] DR      |               | web container :8080                              |
|   timeout 1s, retries, faults  [03]                |               |   web:1.0 (v1) or web:1.1 (v2)                   |
|   picks a Pod IP itself (EDS)                      |               |                                                  |
|   client cert spiffe://.../sa/client               |               |                                                  |
+----------------------------------------------------+               +--------------------------------------------------+

DOWNSTREAM for the client's proxy = the curl container    UPSTREAM for the client's proxy = the web Pod's proxy
DOWNSTREAM for the web Pod's proxy = the client's proxy   UPSTREAM for the web Pod's proxy = the web container
```

What to notice:
1. **Every Pod in `mesh` shows `2/2`.** The namespace label `istio-injection: enabled` [01] makes istiod's webhook add `istio-init` (iptables rules) and `istio-proxy` (Envoy) to each Pod. Nobody changed the Deployment YAML.
2. **The curl container doesn't know there's a proxy.** It calls `web` on port 80. iptables quietly sends the connection to the Pod's own Envoy on port 15001.
3. **The client's Envoy decides where the call goes.** The 80/20 split, the header rule, timeouts, retries and faults are all applied *before* the request leaves the client Pod. It picks the web Pod's IP itself, from EDS, so kube-proxy isn't used.
4. **The web Pod's Envoy decides whether the call is allowed.** It checks mTLS and the caller's identity, then hands the request to the app on `localhost:8080`. A `POST` is refused with `403` before the app ever sees it.
5. **Downstream and upstream depend on which Envoy you ask** (last two lines). One call writes **two** access-log lines, one in each proxy.

---

## 2. Istio's control plane vs the Envoy data plane

The **control plane decides**; the **data plane does**. In M10, istiod is also the mesh's **certificate authority** and its **sidecar injector**.

| | Istio's control plane | Envoy data plane |
|---|---|---|
| In this lab | Deployment `istiod` in `istio-system` (1 Pod) | An `istio-proxy` container in **every** Pod in `mesh` (5 in total: 2 web-v1, 2 web-v2, 1 client) |
| Created by | You: `istioctl install --set profile=minimal` (Ex 1) | istiod's **mutating webhook**, when each Pod is created in a namespace labelled `istio-injection: enabled` (Ex 2) |
| Jobs | **Inject** sidecars into new Pods. **Watch** Services, EndpointSlices, Pods, DestinationRules, VirtualServices, PeerAuthentications, AuthorizationPolicies. **Translate** them into Envoy config and **push** it over xDS. **Issue** each workload a 24-hour certificate with its SPIFFE ID | **Intercept** all traffic in and out of its Pod. **Route** outbound calls (splits, header matches, timeouts, retries, faults). **Encrypt** with mTLS. **Check** inbound callers against policy. **Log** every request |
| Ports | `15012` xDS and certificates (TLS), `15017` injection webhook | `15001` outbound, `15006` inbound, `15000` admin (localhost only), `15021` health |
| Sees your requests? | Never | Every one, twice per call (once in each Pod) |
| Busy when… | Pods, Services or Istio objects **change** | **Traffic** grows |
| Cost | One Deployment per cluster | One proxy **per Pod**: CPU and memory in every Pod |
| How to check it | `istioctl proxy-status` (which proxies are `SYNCED`), `istioctl analyze`, istiod logs | `istioctl proxy-config clusters/endpoints/routes/secret`, access logs with `-c istio-proxy` |

Compared with M9:

| | M9 (Envoy Gateway) | M10 (Istio) |
|---|---|---|
| Control plane | `envoy-gateway` Pod | `istiod` Pod |
| Data plane | One Envoy Deployment per Gateway, at the edge | One Envoy sidecar in every Pod |
| Traffic | North-south: from outside into the cluster | East-west: between services inside the cluster |
| Who routes | The gateway's Envoy | The **caller's** sidecar |
| Your input | Gateway, HTTPRoute | VirtualService, DestinationRule (Istio also accepts HTTPRoute) |
| Identity and mTLS | No | Yes: SPIFFE certificates from istiod |
| Rule order | Gateway API precedence (most specific wins) | **First match wins**, top to bottom |

**What happens when each one fails:**

| Failure | Traffic | New changes | Why |
|---|---|---|---|
| istiod down | **Keeps flowing** with the last config | **Don't apply.** New Pods aren't injected while the webhook is down (by default they fail to be created). Certificates aren't renewed: after about 24 hours, mTLS starts failing | The proxies keep their last good config and certificate in memory |
| One `istio-proxy` down | That Pod's traffic **stops** | | All traffic in and out of the Pod goes through its proxy |
| Bad config (e.g. subset `v3`, the break-fix) | Most requests work; the share sent to the missing subset gets `503 NC` | `istioctl analyze` reports `IST0101` | The route points at an Envoy cluster that doesn't exist |

---

### Is the sidecar the same Envoy as M9's Envoy Gateway?

It's the same software (the Envoy proxy binary), but a different copy, in a different place, doing a different job, configured by a different control plane.

| | M9: Envoy Gateway's Envoy | M10: `istio-proxy` sidecar |
|---|---|---|
| Where it runs | Its **own Deployment** `envoy-default-shop-<hash>` in `envoy-gateway-system` | A **container inside each app Pod** |
| How many | One per Gateway (1 in the lab) | One per Pod (5 in the lab) |
| Who created it | The `envoy-gateway` controller, when Gateway `shop` was created | istiod's **injection webhook**, when each Pod was created in the labelled namespace |
| Who configures it | `envoy-gateway` (from Gateway, HTTPRoute) | `istiod` (from VirtualService, DestinationRule, PeerAuthentication, AuthorizationPolicy) |
| Traffic | **North-south**: from outside the cluster in | **East-west**: between Pods inside the cluster |
| Serves | Many apps behind one entry point | Only its own Pod |
| Listens on | `10080` | `15001` outbound, `15006` inbound (all the Pod's traffic, redirected by iptables) |
| Identity / mTLS | No | Yes: a SPIFFE certificate per Pod |

**The Istio piece that plays M9's role is the Istio ingress gateway:** a standalone Envoy Deployment at the edge, configured by istiod. The lab leaves it out (`profile=minimal`) because M9 already covered north-south traffic. In production, a browser request usually passes through three Envoys:

```
browser -> ingress gateway Envoy (edge, like M9) -> app sidecar Envoy (outbound :15001)
        -> web Pod sidecar Envoy (inbound :15006) -> web container :8080
```

---

## 3. The YAMLs, annotated with the box each line builds

### 01-mesh-app.yaml (the app, joining the mesh)

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: mesh
  labels: {istio-injection: enabled, course: k8s-pe}   # -> istiod's webhook adds istio-init + istio-proxy to every Pod here
---
kind: ServiceAccount
metadata: {name: web, namespace: mesh}        # -> web Pods' identity: spiffe://cluster.local/ns/mesh/sa/web
---
kind: ServiceAccount
metadata: {name: client, namespace: mesh}     # -> client's identity: spiffe://cluster.local/ns/mesh/sa/client
---
kind: Deployment
metadata: {name: web-v1, labels: {app: web, version: v1}}   # 2 replicas, image web:1.0, serviceAccountName: web
                                                            # -> "version: v1" is what subset v1 selects [02]
kind: Deployment
metadata: {name: web-v2, labels: {app: web, version: v2}}   # 2 replicas, image web:1.1, serviceAccountName: web
---
kind: Service
metadata: {name: web, namespace: mesh}
spec:
  selector: {app: web}                        # -> all 4 web Pods; Istio's Envoy cluster outbound|80||web.mesh...
  ports: [{name: http, port: 80, targetPort: http}]   # -> the port NAME "http" tells Istio to treat it as HTTP
---
kind: Deployment
metadata: {name: client}                      # 1 replica, curl image, serviceAccountName: client, "sleep infinity"
```

### 02-traffic.yaml (how calls to web are routed)

```yaml
kind: DestinationRule                         # WHAT the destinations are
metadata: {name: web, namespace: mesh}
spec:
  host: web.mesh.svc.cluster.local
  subsets:
  - {name: v1, labels: {version: v1}}         # -> Envoy cluster outbound|80|v1|web.mesh.svc.cluster.local (2 Pods)
  - {name: v2, labels: {version: v2}}         # -> Envoy cluster outbound|80|v2|web.mesh.svc.cluster.local (2 Pods)
---
kind: VirtualService                          # HOW calls are routed to them
metadata: {name: web, namespace: mesh}
spec:
  hosts: [web.mesh.svc.cluster.local]         # -> applies to every caller's sidecar that calls "web"
  http:
  - match:                                    # -> rule 0 (checked first): header x-version: v2 -> subset v2
    - headers: {x-version: {exact: v2}}
    route:
    - destination: {host: web.mesh.svc.cluster.local, subset: v2}
  - route:                                    # -> rule 1 (no match = everything else): 80% v1, 20% v2
    - destination: {host: web.mesh.svc.cluster.local, subset: v1}
      weight: 80
    - destination: {host: web.mesh.svc.cluster.local, subset: v2}
      weight: 20
```

**Order matters here.** A VirtualService is checked top to bottom, and the first match wins. Put the catch-all route first, and the header rule is never reached. This is the opposite of the Gateway API in M9, where the most specific rule wins whatever the order.

### 03-resilience.yaml (Ex 4: replaces the VirtualService above)

```yaml
kind: VirtualService
metadata: {name: web, namespace: mesh}
spec:
  hosts: [web.mesh.svc.cluster.local]
  http:
  - timeout: 1s                               # -> the client's Envoy gives up after 1 s: "504 UT"
    route:
    - destination: {host: web.mesh.svc.cluster.local, subset: v1}
    # Ex 4.2 patches in fault.delay (50%, 2s)     -> "DI" in the log
    # Ex 4.3 patches in fault.abort (50%, 503)    -> "503 FI"; then retries: 3 on 5xx
```

All of this runs in the **client's** sidecar, so the web Pods are never touched.

### 04-security.yaml (Ex 5: enforced by the web Pods' sidecars)

```yaml
kind: PeerAuthentication                      # HOW peers must connect
metadata: {name: default, namespace: mesh}
spec:
  mtls: {mode: STRICT}                        # -> plain-text callers (no sidecar) are refused
---
kind: AuthorizationPolicy                     # WHO may do WHAT
metadata: {name: web-allow-client, namespace: mesh}
spec:
  selector: {matchLabels: {app: web}}         # -> enforced by the sidecars of the web Pods
  action: ALLOW
  rules:
  - from:
    - source: {principals: ["cluster.local/ns/mesh/sa/client"]}   # -> the verified SPIFFE ID, not an IP
    to:
    - operation: {methods: ["GET"]}           # -> anything else: "403 RBAC: access denied"
```

---

## 4. The objects on a cluster (example)

Example values from the guide; your hashes and IPs will differ.

### Control plane (namespace `istio-system`)

| Object | Example | Notes |
|---|---|---|
| Deployment `istiod` | `1/1`, image `registry.istio.io/release/pilot:1.30.4` | The only component in `profile=minimal`: no ingress gateway (north-south was M9) |
| Pod `istiod-7f8b47b45b-m4nv9` | `1/1` | Control plane, CA and injector in one Pod |
| Istio CRDs | 15 | `virtualservices`, `destinationrules`, `peerauthentications`, `authorizationpolicies`, … |

### The app (namespace `mesh`, from 01)

| Image | Deployment (labels) | Replicas | ServiceAccount | Service | Selector | Pods selected |
|---|---|---|---|---|---|---|
| `localhost/web:1.0` | `web-v1` (`app=web, version=v1`) | 2, each `2/2` | `web` | `web` (ClusterIP, port `http` 80 → 8080) | `app=web` | 4 (2 v1 + 2 v2) |
| `localhost/web:1.1` | `web-v2` (`app=web, version=v2`) | 2, each `2/2` | `web` | (same) | | |
| `curlimages/curl` | `client` (`app=client`) | 1, `2/2` | `client` | none | | |

Init containers in every Pod: `istio-init restartPolicy=` (runs once) and `istio-proxy restartPolicy=Always` (a native sidecar: starts before the app, stops after it).

### What the proxies were told

**`istioctl proxy-status` (Ex 2):** 5 proxies, each `SUBSCRIBED TYPES 4 (CDS,LDS,EDS,RDS)` from the same istiod.

**Before 02** (Ex 2): one Envoy cluster for the Service, `outbound|80||web.mesh.svc.cluster.local`, with all 4 web Pod IPs as endpoints (`HEALTHY`, `OUTLIER CHECK OK`). Calls round-robin across v1 and v2: about 3 and 3 out of 6.

**After 02** (Ex 3): two more clusters, one per subset, and a weighted route in the **client's** proxy:
```
{ "name": "outbound|80|v1|web.mesh.svc.cluster.local", "weight": 80 }
{ "name": "outbound|80|v2|web.mesh.svc.cluster.local", "weight": 20 }
```
Cluster names read as **direction | port | subset | host**. 100 calls give about `82 web v1`, `18 web v2`; with the header, `10 web v2` out of 10.

**The client's certificate** (Ex 5.1): `URI:spiffe://cluster.local/ns/mesh/sa/client`, valid for 24 hours, issued by istiod and rotated by the proxy.

### Access-log flags you'll see (all from the client's proxy)

| Line in the log | Flag | Meaning | Caused by |
|---|---|---|---|
| `"GET /api/info HTTP/1.1" 200 -` | `-` | None: a normal request | |
| `504 UT response_timeout` | `UT` | Upstream timeout | `timeout: 1s` [03], with `?delay=2` |
| `200` after 2 s | `DI` | Delay injected | `fault.delay` (Ex 4.2) |
| `503 FI fault_filter_abort` | `FI` | Fault injected (abort) | `fault.abort` (Ex 4.3) |
| `503 NC cluster_not_found` | `NC` | No such cluster | subset `v3` (break-fix) |
| `503 UH` | `UH` | No healthy upstream | No Pods in that subset |

---

## 5. How to test the app: which command reaches v1 and v2

`web` is a ClusterIP Service **inside the mesh**, and `profile=minimal` installs no ingress gateway. So the way to test it is from **inside** the mesh: run `curl` in the `client` Pod, so the call goes through the client's sidecar. Set this shortcut first (as in the guide):

```bash
C="kubectl -n mesh exec deploy/client -c curl --"
```

| To reach | Command | Expected |
|---|---|---|
| The normal split (after 02: 80/20) | `$C curl -s web/api/info \| grep -o '"title":"[^"]*"'` | `"title":"web v1"` (sometimes v2) |
| **v2, by header** (rule 0) | `$C curl -s -H 'x-version: v2' web/api/info \| grep -o '"title":"[^"]*"'` | `"title":"web v2"`, every time |
| See the split | `for i in $(seq 100); do $C curl -s web/api/info \| grep -o '"title":"[^"]*"'; done \| sort \| uniq -c` | about `82 web v1`, `18 web v2` |
| Which Pod answered | `$C curl -s web/api/info \| grep -o '"pod":"[^"]*"'` | a `web-v1-…` or `web-v2-…` Pod name |
| A slow call (after 03) | `$C curl -s -o /dev/null -w '%{http_code} after %{time_total}s\n' "web/api/info?delay=2"` | `504 after 1.0s` |
| A refused method (after 04) | `$C curl -s -X POST web/api/info; echo` | `RBAC: access denied` |
| A caller outside the mesh (after 04) | `kubectl exec outsider -- curl -s -o /dev/null -w '%{http_code}\n' --max-time 3 web.mesh/api/info` | `000`: STRICT mTLS resets plain-text connections |

**There's no v1-only rule** in `02-traffic.yaml`: v1 is the default (80%). To send everything to v1, set the weights to 100/0, or add a header rule for v1 above the catch-all (order matters).

**Why not Chrome?** Unlike M9, there's no gateway with a NodePort, and the browser isn't in the mesh. You could run `kubectl -n mesh port-forward svc/web 8080:80` and open `http://localhost:8080/`. But port-forward connects straight into one web Pod. It **bypasses the client-side sidecar**, so the 80/20 split, the header rule and the timeouts don't apply, and you'd see only one Pod. Mesh routing is a property of the **caller's** proxy, so test from a caller inside the mesh. In production, browsers reach a mesh through an **ingress gateway** (an Envoy at the edge, like M9's), which then calls the services through the mesh.

---

## 6. Key takeaways

- **Two Envoys per call.** The caller's sidecar routes (splits, header matches, timeouts, retries, faults). The receiver's sidecar secures (mTLS, AuthorizationPolicy). The apps never change.
- **istiod is three things.** It's the control plane (xDS), the certificate authority (SPIFFE IDs) and the sidecar injector (mutating webhook). It never sees a request.
- **Injection is a namespace label.** `istio-injection: enabled` plus a webhook turns every new Pod into `2/2`, with `istio-proxy` as a native sidecar.
- **DestinationRule = what, VirtualService = how.** Subsets come from Pod labels; weights and matches decide which subset gets each call. VirtualService rules are checked **top to bottom, first match wins**.
- **Identity, not IP.** Each Pod's certificate carries `spiffe://cluster.local/ns/<namespace>/sa/<serviceaccount>`. AuthorizationPolicy names a ServiceAccount, so Pods can move and scale freely.
- **PeerAuthentication = how peers connect; AuthorizationPolicy = who may do what.** STRICT refuses plain text; ALLOW with a principal and a method refuses everyone else with a `403`, before the app sees the request.
- **Read the flags.** `UT`, `DI`, `FI`, `NC` and `UH` in the client's access log tell you which rule acted. Run `istioctl analyze` before every apply.
- **Same Envoy, different job.** In M9 it's the front door for the whole cluster; in M10 it's an assistant and a bodyguard inside every Pod.
- **Test from inside the mesh.** Routing happens in the caller's proxy. port-forward and callers outside the mesh skip it.
