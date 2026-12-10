# M9 Exercise 3: from YAML to Envoy, box by box

This page follows one request from `curl` on your VM to a web Pod. It shows which line of `01-app.yaml`, `02-gateway.yaml` and `03-routes.yaml` creates each box along the way. Read it with [Exercise 3](README.md#exercise-3-gateway-api-with-envoy-gateway-32) open. The names and IPs are an example from one lab VM; your Pod hashes, ClusterIPs and Pod IPs will differ.

---

## 1. The diagram

Read it left to right, then down. `[01]`, `[02]` and `[03]` show which file creates each box.

```
                                                      ENVOY'S CONTROL PLANE (not the Kubernetes control plane)
                                                      +------------------------------------------------------------------------+
                                                      | Pod envoy-gateway-fcd656f6-9wwlr  10.244.1.5 on lab-worker2  (Ex 3.1)  |
                                                      | Service envoy-gateway 10.96.212.1 :18000 = xDS server :9443 = webhook  |
                                                      | watches: GatewayClass eg [02]  EnvoyProxy kind-nodeport [02]           |
                                                      |          Gateway shop [02]     HTTPRoute web [03]                      |
                                                      |          Services + EndpointSlices web-v1 / web-v2 [01]                |
                                                      +------------------------------------------------------------------------+
                                                                                           | xDS over gRPC (LDS, RDS, CDS, EDS)
                                                                                           v
 DOWNSTREAM                                           ENVOY DATA PLANE  Pod envoy-default-shop-5be479ca-846b8b5c98-l7pm2
                                                      10.244.2.4 on lab-worker   envoy 1.40.2 + shutdown-manager (2/2)
+---------------------+     +-------------------+     +------------------------------------------------------------------------+
| curl on the VM      |     | VM :30080         |     | (1) LISTENER default/shop/http :10080   [02] Gateway listener http:80  |
| -H 'Host: shop.lab' |---->| kind port mapping |---->| (2) HCM (HTTP connection manager)       [02] protocol: HTTP            |
| localhost:30080     |     | NodePort 30080    |     | (3) VIRTUAL HOST default/shop/http/shop_lab        [03] hostnames      |
+---------------------+     | [02] EnvoyProxy   |     | (4) ROUTES, tried in order              [03] rules                     |
                            |   type: NodePort  |     |     rule 0  header x-version: v2      -> .../rule/0 -> web-v2          |
                            |   nodePort: 30080 |     |     rule 1  prefix /v2, rewrite to /  -> .../rule/1 -> web-v2          |
                            | Service           |     |     rule 2  prefix /  90 / 10         -> .../rule/2 -> web-v1 + web-v2 |
                            |   envoy-default-  |     | (5) CLUSTERS httproute/default/web/rule/0, /1, /2                      |
                            |   shop-5be479ca   |     | (6) ENDPOINTS = Pod IPs from EndpointSlices (9, all healthy)           |
                            |   10.96.26.141    |     |     rule/0: 10.244.2.3, 10.244.3.2                                     |
                            |   80:30080/TCP    |     |     rule/1: 10.244.2.3, 10.244.3.2                                     |
                            | kube-proxy picks  |     |     rule/2: 10.244.1.3, 2.2, 3.3 (v1) + 10.244.2.3, 3.2 (v2)           |
                            |   the Envoy Pod   |     +------------------------------------------------------------------------+
                            +-------------------+
                            kube-proxy used on        Envoy picks the Pod itself: the Service ClusterIPs
                            the way IN only           (10.96.30.31, 10.96.194.83) are never used on the way OUT
                                                                       |                                      |
                                                                       v                                      v
 UPSTREAM
                                                      +---------------------------------+    +---------------------------------+
                                                      | web-v1  image web:1.0  [01]     |    | web-v2  image web:1.1  [01]     |
                                                      | from EndpointSlice of web-v1    |    | from EndpointSlice of web-v2    |
                                                      |   10.244.1.3:8080  lab-worker2  |    |   10.244.2.3:8080  lab-worker   |
                                                      |   10.244.2.2:8080  lab-worker   |    |   10.244.3.2:8080  lab-worker3  |
                                                      |   10.244.3.3:8080  lab-worker3  |    +---------------------------------+
                                                      +---------------------------------+
                                                      rule/2: 90% of requests                rules 0 and 1: 100%; rule/2: 10%
```

What to notice, left to right:
1. **Downstream to NodePort.** kind maps only port 30080 from your VM into the cluster, which is why `02` pins `nodePort: 30080`. Gateway `shop` shows an `ADDRESS` like `10.89.0.6`: a kind node container's IP on the Podman network, not a load balancer.
2. **Listener `:10080`.** Gateway port 80 becomes 10080 inside Envoy, so Envoy can run without root. The Service maps 80 to it.
3. **Boxes (3) to (6) stay empty until `03` is applied.** Before that, every request gets a 404 from Envoy. One `kubectl apply` adds the host, 3 clusters and 9 endpoints, with no Envoy restart.
4. **Upstream.** Envoy sends straight to Pod IPs on 8080, so the split follows the route weights (90/10), not the Pod count (3 vs 2).

---

## 2. Envoy's control plane vs the Envoy data plane

The **control plane decides**; the **data plane does**. Neither does the other's job: the controller never touches a request, and Envoy never reads a Kubernetes object.

| | Envoy's control plane | Envoy data plane |
|---|---|---|
| In this lab | Deployment `envoy-gateway` in `envoy-gateway-system` | Deployment `envoy-default-shop-<hash>` in `envoy-gateway-system` |
| Created by | You: `helm install eg` (Ex 3.1) | The control plane, when you created Gateway `shop` (Ex 3.2) |
| Job | **Watch, translate, push.** Watches GatewayClass, Gateway, HTTPRoute, EnvoyProxy, Services and EndpointSlices. Writes status conditions (`Accepted`, `Programmed`, `ResolvedRefs`). Serves the Envoy config over xDS. Also creates the Envoy Deployment and Service for each Gateway | **Receive, apply, forward.** Accepts connections, matches host, path and headers, picks an endpoint, forwards the request, retries, writes access logs |
| Talks to | The Kubernetes API server (watch) and the Envoy Pods (xDS) | Clients (downstream) and Pods (upstream); the control plane only for config |
| Ports | `18000` xDS server, `9443` webhook | `10080` listener (Service port 80, NodePort 30080), `19000` admin |
| Sees your requests? | Never | Every one |
| Busy when… | Routes, Services or Pods **change** | **Traffic** grows |
| Scales with | The number of routes and endpoints (usually 1-2 replicas) | Requests per second (more replicas in EnvoyProxy, or an HPA) |
| Written in | Go (Envoy Gateway) | C++ (Envoy) |
| How to check it | `kubectl get gateway shop`, `kubectl get httproute web -o yaml` (status), its logs | Access logs and response flags, `/config_dump`, `/clusters`, `/stats` on port 19000 (Ex 3.5) |
| Like, in Kubernetes itself | The API server and controllers | The kubelet and container runtime |

**Not the same as the Kubernetes control plane.** The Kubernetes control plane (API server, etcd, scheduler) runs on the kind node `lab-control-plane`. Envoy's control plane is an ordinary Pod on a worker. When you apply an HTTPRoute, the API server stores it. Then Envoy Gateway's controller sees it, translates it and pushes it to Envoy.

**What happens when each one fails:**

| Failure | Traffic | New changes | Why |
|---|---|---|---|
| Control plane down | **Keeps flowing** with the last config | **Don't apply**: a new or changed HTTPRoute never reaches Envoy | Envoy keeps its last good config in memory |
| Envoy Pod down | **Stops** until a new Pod is Ready | Kept in the API, waiting | A new Envoy Pod starts empty and fetches its config from the control plane |
| Bad config (e.g. a route to a missing Service) | Other routes work; that rule gets `503` | Reported on the route: `ResolvedRefs=False` | The control plane checks and reports; Envoy rejects anything invalid and keeps the last good version |

**Optional, try it** (2 minutes, fully undone at the end):

```bash
kubectl -n envoy-gateway-system scale deploy envoy-gateway --replicas=0
curl -s -H 'Host: shop.lab' localhost:30080/api/info | jq -r .title          # still answers
kubectl patch httproute web --type=json -p '[{"op":"replace","path":"/spec/rules/2/backendRefs/0/weight","value":0},{"op":"replace","path":"/spec/rules/2/backendRefs/1/weight","value":100}]'
for i in $(seq 20); do curl -s -H 'Host: shop.lab' localhost:30080/api/info | jq -r .title; done | sort | uniq -c
kubectl -n envoy-gateway-system scale deploy envoy-gateway --replicas=1
kubectl -n envoy-gateway-system rollout status deploy envoy-gateway
for i in $(seq 20); do curl -s -H 'Host: shop.lab' localhost:30080/api/info | jq -r .title; done | sort | uniq -c
kubectl apply -f 03-routes.yaml                                                # back to 90/10
```

What you should see: with the control plane at 0, traffic still flows and the split stays about 90/10, even though the HTTPRoute now says 0/100. Once the control plane is back, all 20 requests go to `web v2`. The Kubernetes API accepted your change straight away; Envoy only heard about it when its own control plane returned.

---

## 3. The YAMLs, annotated with the box each line builds

### 02-gateway.yaml (the platform team's part)

```yaml
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: EnvoyProxy                      # settings for the Envoy Pod and Service
metadata:
  name: kind-nodeport
  namespace: envoy-gateway-system
spec:
  provider:
    type: Kubernetes
    kubernetes:
      envoyDeployment:
        container:
          image: docker.io/envoyproxy/envoy:distroless-v1.40.2   # -> the Envoy Pod (image already in kind)
      envoyService:
        type: NodePort                # -> Service type NodePort, not LoadBalancer
        patch:
          type: StrategicMerge
          value:
            spec:
              ports:
              - port: 80
                nodePort: 30080       # -> the port kind maps to your VM
---
apiVersion: gateway.networking.k8s.io/v1
kind: GatewayClass
metadata: {name: eg}
spec:
  controllerName: gateway.envoyproxy.io/gatewayclass-controller   # -> the envoy-gateway Pod owns this class
  parametersRef:                      # -> use the EnvoyProxy settings above
    group: gateway.envoyproxy.io
    kind: EnvoyProxy
    name: kind-nodeport
    namespace: envoy-gateway-system
---
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata: {name: shop, namespace: default}   # -> creates Envoy Deployment + Service envoy-default-shop-<hash>
spec:
  gatewayClassName: eg
  listeners:
  - name: http                        # -> box 1 LISTENER (and box 2 HCM, because HTTP)
    protocol: HTTP
    port: 80                          # -> Service port 80; Envoy listens on 10080 (non-root)
    allowedRoutes: {namespaces: {from: Same}}   # -> only HTTPRoutes in "default" may attach
```

### 03-routes.yaml (the app team's part)

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: web, namespace: default}
spec:
  parentRefs: [{name: shop}]          # -> attach to Gateway shop's listener (box 1 -> 3)
  hostnames: ["shop.lab"]             # -> box 3 VIRTUAL HOST default/shop/http/shop_lab
  rules:
  - matches:                          # -> rule 0 -> cluster httproute/default/web/rule/0
    - headers: [{name: x-version, value: v2}]
    backendRefs: [{name: web-v2, port: 80}]
  - matches:                          # -> rule 1 -> cluster httproute/default/web/rule/1
    - path: {type: PathPrefix, value: /v2}
    filters:
    - type: URLRewrite                # -> /v2/api/info becomes /api/info
      urlRewrite: {path: {type: ReplacePrefixMatch, replacePrefixMatch: /}}
    backendRefs: [{name: web-v2, port: 80}]
  - matches:                          # -> rule 2 -> cluster httproute/default/web/rule/2
    - path: {type: PathPrefix, value: /}
    backendRefs:                      # -> Envoy weighted clusters
    - {name: web-v1, port: 80, weight: 90}
    - {name: web-v2, port: 80, weight: 10}
```

**Why three rules?** Each one is a different way to reach v2, and together they are the stages of a canary rollout:

| Rule | Match | Who uses it in real life |
|---|---|---|
| 0 | header `x-version: v2` | Testers and internal users, who add the header on purpose; real users never send it |
| 1 | path `/v2…`, rewritten to `/` | Anyone who can't easily set a header, e.g. a quick check in a browser |
| 2 | path `/`, 90/10 | Everyone else: a random 10% of real traffic gets the canary |

**Which rule wins?** Not the order in the file. The Gateway API defines precedence: an exact path beats a prefix, a longer prefix beats a shorter one, and with the same path, more header matches win. So `/v2` (rule 1) and `/` plus a header (rule 0) are both checked before the plain `/` (rule 2). (Istio's VirtualService in M10 is different: there the first matching route in the list wins.)

### 01-app.yaml (what the routes point at)

| Object | Labels / selector | Replicas | Port | Used by |
|---|---|---|---|---|
| Deployment `web-v1` | `app: web, version: v1`, image `localhost/web:1.0` | 3 | container 8080 | |
| Deployment `web-v2` | `app: web, version: v2`, image `localhost/web:1.1` | 2 | container 8080 | |
| Service `web-v1` | selector `app: web, version: v1` | selects 3 Pods | 80 → 8080 | HTTPRoute rule 2 (90%) |
| Service `web-v2` | selector `app: web, version: v2` | selects 2 Pods | 80 → 8080 | HTTPRoute rules 0, 1, and rule 2 (10%) |
| Service `web` | selector `app: web` | selects 5 Pods | 80 → 8080 | Ex 1-2 only, not used by the Gateway |

---

## 4. The objects on a cluster (example)

Example output from one lab VM. Your hashes, IPs and nodes will differ.

### Envoy's control plane and data plane (namespace `envoy-gateway-system`)

| Object | Example value | Box in the diagram | Notes |
|---|---|---|---|
| Deployment `envoy-gateway` | `1/1`, image `envoyproxy/gateway:v1.10.0` | control plane | Installed by `helm install eg` (Ex 3.1) |
| Pod `envoy-gateway-fcd656f6-9wwlr` | `10.244.1.5` on lab-worker2 | control plane | An ordinary Pod on a worker, not on `lab-control-plane` |
| Service `envoy-gateway` | ClusterIP `10.96.212.1`, ports `18000, 18001, 18002, 19001, 9443` | control plane | **18000 is the xDS server** the Envoy Pods connect to |
| Deployment `envoy-default-shop-5be479ca` | `1/1`, containers `envoy` + `shutdown-manager` | Envoy Pod | Created by the controller for Gateway `shop` |
| Pod `envoy-default-shop-5be479ca-846b8b5c98-l7pm2` | `2/2`, `10.244.2.4` on lab-worker | Envoy Pod | `2/2` = Envoy plus the shutdown manager, which drains connections before the Pod stops |
| Service `envoy-default-shop-5be479ca` | NodePort `10.96.26.141`, `80:30080/TCP` | NodePort → Service | From `02` EnvoyProxy |

### Gateway API objects

| Object | Example value | From |
|---|---|---|
| GatewayClass `eg` | `ACCEPTED True` | 02 |
| EnvoyProxy `kind-nodeport` | present in `envoy-gateway-system` | 02 |
| Gateway `shop` | `CLASS eg`, `ADDRESS 10.89.0.6`, `PROGRAMMED True` | 02 |
| HTTPRoute `web` | before Ex 3.3: `NotFound`; after: `Accepted=True`, `ResolvedRefs=True` | 03 |

### The app (namespace `default`, from 01)

| Image | Deployment | Replicas | Service | ClusterIP | Pods selected (IP, node) |
|---|---|---|---|---|---|
| `localhost/web:1.0` | `web-v1` | 3/3 | `web-v1` | `10.96.30.31` | `10.244.3.3` lab-worker3, `10.244.2.2` lab-worker, `10.244.1.3` lab-worker2 |
| `localhost/web:1.1` | `web-v2` | 2/2 | `web-v2` | `10.96.194.83` | `10.244.2.3` lab-worker, `10.244.3.2` lab-worker3 |

### What Envoy was told (`config_dump` and `/clusters`, Ex 3.5)

**After Ex 3.2 (Gateway only):**
```
default/shop/http 10080                         <- box 1: listener; no virtual hosts, no clusters yet
```

**After `kubectl apply -f 03-routes.yaml`:**
```
default/shop/http 10080                         <- box 1 (unchanged)
default/shop/http/shop_lab                      <- box 3: from 03 hostnames
httproute/default/web/rule/0                    <- box 5: from 03 rule 0
httproute/default/web/rule/1                    <- box 5: from 03 rule 1
httproute/default/web/rule/2                    <- box 5: from 03 rule 2
```

**Box 6, Envoy's endpoints per cluster:**

| Envoy cluster | Endpoint (Pod IP:8080) | Pod | Via Service |
|---|---|---|---|
| `rule/0`, `rule/1` | `10.244.2.3`, `10.244.3.2` | the 2 web-v2 Pods | web-v2 |
| `rule/2` | `10.244.1.3`, `10.244.2.2`, `10.244.3.3` | the 3 web-v1 Pods | web-v1 (90%) |
| `rule/2` | `10.244.2.3`, `10.244.3.2` | the 2 web-v2 Pods | web-v2 (10%) |

The endpoints are exactly the EndpointSlice IPs, on port 8080. The Service ClusterIPs appear nowhere, so **Envoy sends straight to Pods**. There is **one cluster per rule, not per Service**: the web-v2 Pods appear in three clusters.

---

## 5. How to test the app: which URL reaches v1 and v2

The Gateway only answers requests whose `Host` header is `shop.lab`. `shop.lab` is a made-up name: no DNS knows it. So you send the request to `localhost:30080` and set the header yourself with `curl -H`. That's name-based virtual hosting, the same thing a real load balancer does for `shop.example.com`.

Run these on your lab VM (section 6 shows the same in Chrome):

| To reach | Command | Expected |
|---|---|---|
| The normal split (about 9 in 10 to v1) | `curl -s -H 'Host: shop.lab' localhost:30080/api/info \| jq -r .title` | `web v1` (sometimes `web v2`) |
| **v2, by header** (rule 0) | `curl -s -H 'Host: shop.lab' -H 'x-version: v2' localhost:30080/api/info \| jq -c '{title,version}'` | `{"title":"web v2","version":"1.1"}` |
| **v2, by path** (rule 1) | `curl -s -H 'Host: shop.lab' localhost:30080/v2/api/info \| jq -c '{title,version}'` | `{"title":"web v2","version":"1.1"}` |
| The home page through the split | `curl -s -H 'Host: shop.lab' localhost:30080/ \| grep -o '<title>.*</title>'` | the v1 or v2 page title |
| See the split | `for i in $(seq 200); do curl -s -H 'Host: shop.lab' localhost:30080/api/info \| jq -r .title; done \| sort \| uniq -c` | about `181 web v1`, `19 web v2` (Ex 3.4) |
| A host no route claims | `curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: other.lab' localhost:30080/` | `404` |
| No Host header set | `curl -s -o /dev/null -w '%{http_code}\n' localhost:30080/api/info` | `404`: the host is then `localhost:30080`, which no route claims |

**There is no web-v1-only URL**, by design: v1 is what everyone gets by default (90%). To send *all* traffic to v1, set the weights to 100/0 (Ex 3.4 shows the patch), or add your own rule, for example a header `x-version: v1` pointing at `web-v1`.

---

## 6. Testing in Chrome on the VM

Typing `http://localhost:30080/` gives a 404: the browser sends `Host: localhost:30080`, and no route claims that host. Chrome must know that `shop.lab` means your VM. You can tell it with a start-up flag, with no `/etc/hosts` change and no root:

```bash
google-chrome --user-data-dir=$HOME/.config/chrome-shoplab \
  --host-resolver-rules="MAP shop.lab 127.0.0.1" http://shop.lab:30080/ &
```

The separate `--user-data-dir` starts a fresh Chrome that uses the flag. Without it, the window joins a Chrome that is already running and the flag is ignored. Chrome now sends `Host: shop.lab:30080`. Envoy Gateway ignores the port when it matches hostnames, so this matches the route. You can check that first with `curl -s --resolve shop.lab:30080:127.0.0.1 http://shop.lab:30080/api/info | jq -r .title`, which sends exactly what Chrome sends.

| URL | Rule | You get |
|---|---|---|
| `http://shop.lab:30080/` | rule 2 (90/10) | Mostly the v1 page; refresh a few times and about 1 in 10 is v2 (teal colour) |
| `http://shop.lab:30080/api/info` | rule 2 | JSON with `title` and `pod`; refresh to watch the Pod change |
| `http://shop.lab:30080/v2/api/info` | rule 1 (path) | Always `web v2` |
| `http://shop.lab:30080/v2/` | rule 1 | The v2 page. If its CSS or JS loads from `/static/…`, those requests skip `/v2` and go through the 90/10 split; use `/v2/api/info` for a clean check |
| `http://localhost:30080/` | none | `404`: the host doesn't match |

**The header rule (rule 0) in Chrome:** a browser can't add `x-version: v2` on its own. Add it with a header extension (for example ModHeader) in the `chrome-shoplab` profile, and every page is v2. That's how testers use header-based canaries in real life.

In production, none of this is needed: a DNS record for the real name points at the load balancer, and the browser sends the right `Host` header by itself.

---

## 7. Key takeaways

- **02 builds the door, 03 builds the signposts.** `02-gateway.yaml` (platform team) decides how Envoy runs, on which port, and who may attach routes. `03-routes.yaml` (app team) decides which host, path or header goes to which Pods.
- **The control plane decides, the data plane does.** Envoy Gateway's controller watches Kubernetes and pushes config over xDS. Envoy handles every request. If the controller stops, traffic keeps flowing with the last config, but changes stop applying.
- **Two different control planes.** Kubernetes' control plane is on `lab-control-plane`. Envoy's control plane is an ordinary Pod on a worker.
- **The Host header picks the route.** `localhost:30080` decides where the packet goes; `Host: shop.lab` decides which routes apply. Without a matching host, Envoy answers 404 itself.
- **Envoy sends straight to Pods.** It reads EndpointSlices and skips the Service ClusterIP. That's why the split follows the weights (90/10), not the Pod count (3 vs 2).
- **The most specific rule wins**, by Gateway API precedence, not by order in the file. The header and `/v2` rules are side doors for testers; `/` is for everyone.
- **Config changes without restarts.** Applying an HTTPRoute added a virtual host, 3 clusters and 9 endpoints to a running Envoy: xDS at work.
