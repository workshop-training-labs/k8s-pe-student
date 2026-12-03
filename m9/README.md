# M9 · Services deep dive and north-south traffic with Gateway API

Outline topics 3.1 and 3.2. You look underneath a Service (EndpointSlices, kube-proxy rules, headless DNS, traffic policies), route traffic into kind with **Gateway API** (Envoy Gateway) including a 90/10 canary, then expose the web tier on OKE through a real **OCI Network Load Balancer**.

**Time:** about 2 hours (kind: 1 h 20 min; OKE: 40 min).

**You need:** the baseline (kind cluster, `localhost/web:1.0` and `1.1` in kind; on OKE your namespace `student$NN`, OCIR repo `student$NN/web` and Secret `ocir-pull` from M2). Behind? `lab start m9`.

> **DRAFT, not yet tested on a lab VM.** Blocks marked **Expected (draft)** describe what should happen; the test run replaces them with real output.

## Before you start

**Starting state:** kind cluster `lab` with both web images loaded; OKE context `oke` from M2.

```bash
lab status
lab images m9                      # load this module's pre-pulled images into kind (1-3 min)
podman exec lab-worker crictl images | grep localhost/web     # 1.0 and 1.1
kubectl config get-contexts                                   # kind-lab and oke
cp -r ~/lab/course/m9 ~/lab/work/ && cd ~/lab/work/m9
```

**Why Gateway API, not Ingress?** The community ingress-nginx controller was retired in March 2026: no more releases or security fixes. Kubernetes recommends Gateway API, which splits the job between roles (platform team: `GatewayClass` and `Gateway`; app teams: `HTTPRoute`) and expresses weights, header matches and rewrites in the API instead of controller-specific annotations. The same `HTTPRoute` works with Envoy Gateway, Istio (M10), and Oracle's documented Envoy Gateway setup on OKE.

## Exercise 1: What a Service really is (3.1)

**1.1 The app and its Services.**

```bash
kubectl apply -f 01-app.yaml
kubectl rollout status deploy/web-v1 && kubectl rollout status deploy/web-v2
kubectl get svc web web-v1 web-v2 web-headless
kubectl get endpointslices -l kubernetes.io/service-name=web -o wide
```

**Expected (draft):** `web`, `web-v1` and `web-v2` get a ClusterIP from `10.96.0.0/16`; `web-headless` shows `CLUSTER-IP None`. The `web` EndpointSlice lists 5 Pod IPs (3 v1 + 2 v2) on port 8080.

**1.2 Readiness decides membership.**

```bash
POD=$(kubectl get pod -l version=v2 -o name | head -1)
kubectl exec $POD -- sh -c 'kill 1'; sleep 1
kubectl get endpointslices -l kubernetes.io/service-name=web -o jsonpath='{range .items[0].endpoints[*]}{.targetRef.name} ready={.conditions.ready}{"\n"}{end}'
```

**Expected (draft):** for a few seconds the restarted Pod is listed with `ready=false` (and `serving`/`terminating` conditions), then `ready=true` again. kube-proxy only sends traffic to ready endpoints; the EndpointSlice keeps the others so controllers and meshes can see them.

**1.3 How kube-proxy implements the ClusterIP.**

```bash
CIP=$(kubectl get svc web -o jsonpath='{.spec.clusterIP}'); echo $CIP
kubectl -n kube-system get cm kube-proxy -o jsonpath='{.data.config\.conf}' | grep '^mode'
podman exec lab-worker iptables-save -t nat | grep -E "KUBE-SVC.*default/web:http" | head -3
podman exec lab-worker iptables-save -t nat | grep -A6 "^-A KUBE-SVC-.*default/web:http" | grep -o 'probability [0-9.]*' | head
```

**Expected (draft):** mode `iptables` (empty means the default, iptables). One `KUBE-SVC-…` chain for `default/web:http`, jumping to five `KUBE-SEP-…` chains with probabilities 0.2, 0.25, 0.33, 0.5 and (last) unconditional: that is how iptables picks one of five endpoints uniformly. Every node has the same rules: a ClusterIP is not an address any interface owns.

**Why it matters:** this is why `ping` to a ClusterIP fails while `curl` works, and why a Service with an empty EndpointSlice "rejects" connections immediately. kube-proxy can also run in `nftables` mode (GA since 1.33) or be replaced by eBPF (Cilium); the Service API stays the same.

**1.4 Headless Services and DNS.**

```bash
kubectl run dns --rm -it --image=docker.io/curlimages/curl:latest --restart=Never -- sh
# inside the Pod:
nslookup web
nslookup web-headless
curl -s web-headless:8080/api/info | grep -o '"pod":"[^"]*"'
exit
```

**Expected (draft):** `web` resolves to one address (the ClusterIP). `web-headless` resolves to five A records, one per ready Pod. With a headless Service the **client** picks the Pod: that's what StatefulSets (M11), databases and gRPC clients that balance themselves use.

**1.5 Zone-aware routing.**

```bash
kubectl patch svc web -p '{"spec":{"trafficDistribution":"PreferClose"}}'
kubectl get endpointslices -l kubernetes.io/service-name=web -o jsonpath='{range .items[0].endpoints[*]}{.targetRef.name} zone={.zone} hints={.hints.forZones[*].name}{"\n"}{end}'
```

**Expected (draft):** each endpoint now carries a `hints` zone equal to its own zone. kube-proxy on a node in `zone-a` prefers the endpoints hinted for `zone-a`. On OKE, zones are fault/availability domains: keeping traffic in-zone saves latency, and on multi-AD regions, cross-AD transfer.

```bash
kubectl patch svc web --type=json -p '[{"op":"remove","path":"/spec/trafficDistribution"}]'
```

## Exercise 2: NodePort and the client IP (3.1)

```bash
cat 04-nodeport.yaml
kubectl apply -f 04-nodeport.yaml
for i in 1 2 3 4; do curl -s localhost:30090/api/info | jq -r '"\(.pod) on \(.node)"'; done
kubectl patch svc web-np -p '{"spec":{"externalTrafficPolicy":"Local"}}'
for i in 1 2 3 4; do curl -s --max-time 2 localhost:30090/api/info | jq -r '"\(.pod) on \(.node)"' || echo "no answer"; done
```

**Expected (draft):** with `Cluster` (the default) the answers come from v1 Pods on any worker: the node that received the packet forwards it, with SNAT, so the Pod sees the node's IP, not yours. With `Local`, port 30090 on the VM reaches only the **control-plane** node (that's where kind maps it), which runs no web Pod, so requests fail.

**Why it matters:** `externalTrafficPolicy: Local` keeps the client's source IP and avoids a second hop, but only nodes with a ready Pod may answer. Cloud load balancers handle that with health checks on `healthCheckNodePort`: Exercise 4 shows it on OKE.

```bash
kubectl delete -f 04-nodeport.yaml
```

## Exercise 3: Gateway API with Envoy Gateway (3.2)

**3.1 Install Envoy Gateway from the pre-pulled chart.**

```bash
ls ~/lab/charts/gateway-helm-*.tgz
helm install eg ~/lab/charts/gateway-helm-*.tgz -n envoy-gateway-system --create-namespace --wait
kubectl get crd | grep -E 'gateway.networking.k8s.io|gateway.envoyproxy.io' | wc -l
kubectl -n envoy-gateway-system get deploy
```

**Expected (draft):** one controller Deployment `envoy-gateway`, and about 20 CRDs: the Gateway API ones (`gatewayclasses`, `gateways`, `httproutes` …) plus Envoy Gateway's own (`envoyproxies`, policies).

**3.2 GatewayClass and Gateway (the platform team's part).**

```bash
cat 02-gateway.yaml
kubectl apply -f 02-gateway.yaml
kubectl wait --for=condition=Programmed gateway/shop --timeout=120s
kubectl get gatewayclass eg; kubectl get gateway shop
kubectl -n envoy-gateway-system get deploy,svc -l gateway.envoyproxy.io/owning-gateway-name=shop
```

**Expected (draft):** `GatewayClass eg ACCEPTED True`; `Gateway shop PROGRAMMED True`. Envoy Gateway created an **Envoy proxy Deployment and a Service** for this Gateway: its NodePort is 30080 thanks to the `EnvoyProxy` settings. Each Gateway gets its own data plane.

**3.3 HTTPRoute (the app team's part).**

```bash
cat 03-routes.yaml
kubectl apply -f 03-routes.yaml
kubectl get httproute web -o jsonpath='{range .status.parents[0].conditions[*]}{.type}={.status}{"\n"}{end}'
curl -s -H 'Host: shop.lab' localhost:30080/api/info | jq -r .title
curl -s -H 'Host: shop.lab' -H 'x-version: v2' localhost:30080/api/info | jq -r .title
curl -s -H 'Host: shop.lab' localhost:30080/v2/api/info | jq -r .title
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: other.lab' localhost:30080/
```

**Expected (draft):** `Accepted=True`, `ResolvedRefs=True`. Then `web v1` (most of the time), `web v2` (header match), `web v2` (path match, rewritten to `/api/info`) and `404` for a host the route doesn't claim.

**3.4 Measure the canary split.**

```bash
for i in $(seq 200); do curl -s -H 'Host: shop.lab' localhost:30080/api/info | jq -r .title; done | sort | uniq -c
kubectl patch httproute web --type=json -p '[{"op":"replace","path":"/spec/rules/2/backendRefs/0/weight","value":50},{"op":"replace","path":"/spec/rules/2/backendRefs/1/weight","value":50}]'
for i in $(seq 200); do curl -s -H 'Host: shop.lab' localhost:30080/api/info | jq -r .title; done | sort | uniq -c
```

**Expected (draft):** about 180/20, then about 100/100. Weights are per route rule and independent of replica counts: v2 has 2 Pods, v1 has 3, yet the split follows the weights. With a plain Service it would follow the Pod count (2/5 = 40%).

**3.5 Look at what Envoy was told.**

```bash
kubectl -n envoy-gateway-system port-forward deploy/$(kubectl -n envoy-gateway-system get deploy -l gateway.envoyproxy.io/owning-gateway-name=shop -o jsonpath='{.items[0].metadata.name}') 19000:19000 &
sleep 2; curl -s localhost:19000/config_dump | jq -r '.configs[].dynamic_route_configs[]?.route_config.virtual_hosts[]?.name' | sort -u
kill %1
```

**Expected (draft):** a virtual host for `shop.lab`. The Envoy admin interface (port 19000) is the same one Istio's sidecars expose in M10: the API objects you write are translated into Envoy routes, clusters and listeners.

## Exercise 4: A real load balancer on OKE (3.2)

**4.1 Deploy behind an OCI Network Load Balancer.**

```bash
NS=$(oci os ns get --query data --raw-output); REG=ocir.ap-hyderabad-1.oci.oraclecloud.com
sed -e "s#<REGISTRY>#$REG/$NS#" -e "s#<NN>#$NN#" oke/web-nlb.yaml > oke/web-nlb.mine.yaml
grep -E 'image:|load-balancer-type' oke/web-nlb.mine.yaml
kubectl --context oke apply -f oke/web-nlb.mine.yaml
kubectl --context oke get svc web-nlb -w          # Ctrl+C when EXTERNAL-IP appears (1-3 minutes)
```

**Expected (draft):** `EXTERNAL-IP <pending>`, then a public IP. In the Console (**Networking > Load balancers > Network load balancers**, compartment **oke-lab**) a new NLB appears with a name derived from the Service's UID, one listener on port 80 and the three worker nodes as backends.

**4.2 Use it.**

```bash
LB=$(kubectl --context oke get svc web-nlb -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
for i in 1 2 3 4; do curl -s http://$LB/api/info | jq -r '"\(.pod) on \(.node)"'; done
kubectl --context oke get svc web-nlb -o jsonpath='{.spec.healthCheckNodePort}{"\n"}'
kubectl --context oke get events --field-selector involvedObject.name=web-nlb --sort-by=.lastTimestamp | tail -4
```

**Expected (draft):** answers from both web Pods. A `healthCheckNodePort`: the NLB's health check hits it on every node, and only nodes running a web Pod answer healthy, which is how `externalTrafficPolicy: Local` works with a cloud LB. The events show `EnsuringLoadBalancer` then `EnsuredLoadBalancer`: the **cloud-controller-manager** (in OKE's managed control plane) did the OCI API calls for you.

**4.3 Clean up OKE (it costs money while it exists).**

```bash
kubectl --context oke delete -f oke/web-nlb.mine.yaml
kubectl --context oke get svc
kubectl config use-context kind-lab
```

**Expected (draft):** the Service is gone, and within a minute the NLB disappears from the Console. Deleting the Service is the only correct way: an NLB deleted in the Console is recreated by the controller.

## Break-fix challenge

```bash
kubectl patch svc web-v2 -p '{"spec":{"selector":{"app":"web","version":"V2"}}}'
for i in $(seq 50); do curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: shop.lab' localhost:30080/api/info; done | sort | uniq -c
```

About half the canary traffic now fails. Find out why using only `kubectl get`/`describe` on the HTTPRoute, the Service and its EndpointSlice, then fix it.

<details><summary>Hint, then the fix</summary>

`kubectl get endpointslices -l kubernetes.io/service-name=web-v2` shows `ENDPOINTS <unset>`: the selector says `version: V2` (capital V) and label values are case-sensitive, so no Pod matches. The HTTPRoute still sends its 50% to `web-v2`, and Envoy answers `503 no healthy upstream`. Fix: `kubectl apply -f 01-app.yaml` (or patch the selector back to `v2`). An empty EndpointSlice is the first thing to check whenever a Service "doesn't work".

</details>

## Clean-up

```bash
kubectl delete -f 03-routes.yaml -f 02-gateway.yaml --ignore-not-found
helm uninstall eg -n envoy-gateway-system --wait
kubectl delete ns envoy-gateway-system
kubectl get crd -o name | grep -E 'gateway.envoyproxy.io' | xargs -r kubectl delete
kubectl delete -f 01-app.yaml
kubectl get svc
```

The Gateway API CRDs (`*.gateway.networking.k8s.io`) stay: they are standard Kubernetes APIs, and M10 uses them with Istio.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `curl localhost:30080` refuses | Gateway not Programmed yet, or another Service holds 30080 | `kubectl get gateway shop`; `kubectl get svc -A \| grep 30080` |
| HTTPRoute `Accepted=False` | `parentRefs` name wrong, or the Gateway doesn't allow routes from this namespace | `kubectl describe httproute web` |
| `404` for every request | missing `Host: shop.lab` header | add `-H 'Host: shop.lab'` |
| `503 no healthy upstream` | backend Service has no ready endpoints | `kubectl get endpointslices -l kubernetes.io/service-name=<svc>` |
| `helm install eg` times out | Envoy Gateway images not pre-pulled | `kubectl -n envoy-gateway-system describe pod`; tell the instructor |
| OKE `EXTERNAL-IP` stays `<pending>` | NLB quota reached, or the cloud controller can't create it | `kubectl --context oke describe svc web-nlb` (events) |
| OKE curl times out | Service created without the `nlb` annotation (a flexible LB is slower to appear), or Pods not Ready | wait 2 minutes; `kubectl --context oke get pods` |
| OKE `ImagePullBackOff` | `ocir-pull` missing or expired (M2) | recreate it after `podman login` (M2 9.3, 9.5) |
