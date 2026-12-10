# M9 · Services deep dive and north-south traffic with Gateway API

Outline topics 3.1 and 3.2. You look underneath a Service (EndpointSlices, kube-proxy rules, headless DNS, zone-aware routing, traffic policies), route traffic into kind with **Gateway API** (Envoy Gateway) including a 90/10 canary, then expose the web tier on OKE through your own **OCI Network Load Balancer**.

**Time:** about 2 hours (kind: 1 h 20 min; OKE: 40 min).

Key terms: [GLOSSARY.md#m9](../GLOSSARY.md#m9)

**You need:** the baseline (kind cluster `lab`, `localhost/web:1.0` and `1.1` in kind; on OKE your namespace `student$NN`, OCIR repo `student$NN/web` and Secret `ocir-pull` from M2). Behind? `lab start m9`.

## Before you start

**Starting state:** kind cluster `lab` with both web images loaded; OKE context `oke` from M2.

```bash
lab status
lab start m9                       # makes sure localhost/web:1.0 and 1.1 are current and in kind
podman images localhost/web        # 1.0 and 1.1 with different IMAGE IDs
kubectl config get-contexts        # kind-lab (current) and oke
lab images m9                      # load Envoy Gateway's pre-pulled images into kind (about 1 min)
cp -r ~/lab/course/m9 ~/lab/work/ && cd ~/lab/work/m9
```

**Why Gateway API, not Ingress?** The community ingress-nginx controller was retired in March 2026: no more releases or security fixes. Kubernetes recommends Gateway API, which splits the job between roles (platform team: `GatewayClass` and `Gateway`; app teams: `HTTPRoute`) and expresses weights, header matches and rewrites in the API instead of controller-specific annotations. The same `HTTPRoute` works with Envoy Gateway, Istio (M10) and Oracle's documented Envoy Gateway setup on OKE.

## Exercise 1: What a Service really is (3.1)

**1.1 The app and its Services.**

```bash
kubectl apply -f 01-app.yaml
kubectl rollout status deploy/web-v1 && kubectl rollout status deploy/web-v2
kubectl get svc web web-v1 web-v2 web-headless
kubectl get endpointslices -l kubernetes.io/service-name=web -o wide
kubectl get pods -o wide
```

**Expected** (about 5 seconds):

```
NAME           TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)    AGE
web            ClusterIP   10.96.139.95    <none>        80/TCP     4s
web-v1         ClusterIP   10.96.226.194   <none>        80/TCP     4s
web-v2         ClusterIP   10.96.71.67     <none>        80/TCP     4s
web-headless   ClusterIP   None            <none>        8080/TCP   4s
NAME        ADDRESSTYPE   PORTS   ENDPOINTS                                         AGE
web-t2vqh   IPv4          8080    10.244.1.74,10.244.3.96,10.244.3.97 + 2 more...   4s
```

`web` selects `app: web` and so gets all five Pods (3 v1 + 2 v2); `web-v1` and `web-v2` add the `version` label. The EndpointSlice holds Pod IPs on the **target** port 8080, not the Service port 80. `web-headless` has no ClusterIP at all.

**1.2 Readiness decides membership.** Restart one v2 container and watch its endpoint:

```bash
POD=$(kubectl get pod -l version=v2 -o jsonpath='{.items[0].metadata.name}')
kubectl exec $POD -- sh -c 'kill 1'
for i in 1 2 3 4 5; do
  kubectl get endpointslices -l kubernetes.io/service-name=web \
    -o jsonpath='{range .items[0].endpoints[*]}{.targetRef.name} ready={.conditions.ready}{"\n"}{end}' | grep $POD
  sleep 1
done
```

**Expected:**

```
web-v2-747f9d44f-n2k6z ready=false
web-v2-747f9d44f-n2k6z ready=true
web-v2-747f9d44f-n2k6z ready=true
...
```

The container restarts within a second, and for that second the endpoint is `ready=false` (if you only see `true`, run it again: the window is short). kube-proxy sends traffic only to ready endpoints, but the EndpointSlice keeps listing the others, with `serving` and `terminating` conditions, so controllers and meshes can see them.

**1.3 How kube-proxy implements the ClusterIP.**

```bash
kubectl get svc web -o jsonpath='{.spec.clusterIP}{"\n"}'
kubectl -n kube-system get cm kube-proxy -o jsonpath='{.data.config\.conf}' | grep '^mode'
podman exec lab-worker iptables-save -t nat | grep '^-A KUBE-SVC.*default/web:http -> '
```

**Expected:** `mode: iptables`, then five rules in one `KUBE-SVC-…` chain (shortened here):

```
-A KUBE-SVC-CDGG… "default/web:http -> 10.244.1.74:8080"  -m statistic --mode random --probability 0.20000000019 -j KUBE-SEP-SQ6L…
-A KUBE-SVC-CDGG… "default/web:http -> 10.244.2.100:8080" -m statistic --mode random --probability 0.25000000000 -j KUBE-SEP-E4IJ…
-A KUBE-SVC-CDGG… "default/web:http -> 10.244.2.99:8080"  -m statistic --mode random --probability 0.33333333349 -j KUBE-SEP-AFD2…
-A KUBE-SVC-CDGG… "default/web:http -> 10.244.3.96:8080"  -m statistic --mode random --probability 0.50000000000 -j KUBE-SEP-MQQD…
-A KUBE-SVC-CDGG… "default/web:http -> 10.244.3.97:8080"  -j KUBE-SEP-JHTY…
```

The rules are tried in order: 1/5 take the first, 1/4 of the rest the second, then 1/3, 1/2, and the last takes what's left. Every endpoint gets 20%. Each `KUBE-SEP-…` chain does the DNAT to one Pod IP. Every node has the same rules: a ClusterIP isn't an address any interface owns.

**Why it matters:** this is why `ping` to a ClusterIP fails while `curl` works, and why a Service with no endpoints rejects connections at once. kube-proxy can also run in `nftables` mode (GA since 1.33) or be replaced by eBPF (Cilium); the Service API stays the same.

**1.4 Headless Services and DNS.**

```bash
kubectl run dns --rm -it --image=docker.io/curlimages/curl:latest --restart=Never -- sh
# inside the Pod:
nslookup web.default.svc.cluster.local
nslookup web-headless.default.svc.cluster.local
curl -s web-headless:8080/api/info; echo
exit
```

**Expected:** `web` resolves to one address, the ClusterIP (`10.96.139.95`). `web-headless` resolves to **five** addresses, the Pod IPs (`10.244.3.96`, `10.244.1.74`, …), in a different order on each lookup. With a headless Service the **client** picks the Pod: StatefulSets (M11), databases and gRPC clients that balance themselves use this.

Use the full name with this `nslookup`: a short name like `web` makes it try every search domain in `/etc/resolv.conf` (`options ndots:5`), and it prints an `NXDOMAIN` line for each one that fails.

**1.5 Zone-aware routing.** kind's workers carry zone labels like OKE's nodes do:

```bash
kubectl get nodes -L topology.kubernetes.io/zone
kubectl patch svc web -p '{"spec":{"trafficDistribution":"PreferSameZone"}}'
kubectl get endpointslices -l kubernetes.io/service-name=web \
  -o jsonpath='{range .items[0].endpoints[*]}{.targetRef.name} zone={.zone} hints={.hints.forZones[*].name}{"\n"}{end}'
kubectl run t --rm -i --image=docker.io/curlimages/curl:latest --restart=Never \
  --overrides='{"spec":{"nodeName":"lab-worker2"}}' -- \
  sh -c 'sleep 1; for i in $(seq 10); do curl -s web/api/info; echo; done' | grep -o '"pod":"[^"]*"' | sort | uniq -c
```

**Expected:** `lab-worker` is `zone-a`, `lab-worker2` `zone-b`, `lab-worker3` `zone-c`. Each endpoint now has a hint equal to its own zone (`web-v1-…-xnr8x zone=zone-b hints=zone-b`, …). The client on `lab-worker2` (zone-b) sends all 10 requests to the one Pod in zone-b:

```
     10 "pod":"web-v1-5fd97fc9b8-xnr8x"
```

On OKE, zones are availability or fault domains: keeping traffic in-zone saves latency and, across availability domains, data-transfer cost. The older value `PreferClose` still works but Kubernetes 1.36 warns that it's deprecated. Put the Service back:

```bash
kubectl patch svc web --type=json -p '[{"op":"remove","path":"/spec/trafficDistribution"}]'
```

## Exercise 2: NodePort and externalTrafficPolicy (3.1)

A NodePort opens the same port on **every** node. To see which node answers, you send requests to one node's IP from outside all nodes: `podman unshare --rootless-netns` runs a command inside Podman's network, where the kind nodes are plain IP addresses.

```bash
cat 04-nodeport.yaml
kubectl apply -f 04-nodeport.yaml
kubectl get nodes -o wide                         # INTERNAL-IP: each node's address
CP=$(kubectl get node lab-control-plane -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
W2=$(kubectl get node lab-worker2 -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
echo "control-plane $CP, lab-worker2 $W2"
for i in 1 2 3 4; do podman unshare --rootless-netns curl -s http://$CP:30090/api/info | jq -r '"\(.pod) on \(.node)"'; done
```

**Expected:** with `externalTrafficPolicy: Cluster` (the default) the control-plane node runs no web Pod, yet it answers: it forwards each request to a v1 Pod on another node.

```
web-v1-64976bd46-f6p2s on lab-worker
web-v1-64976bd46-v6f5g on lab-worker3
web-v1-64976bd46-v6f5g on lab-worker3
web-v1-64976bd46-f6p2s on lab-worker
```

Now only nodes with a local Pod may answer:

```bash
kubectl patch svc web-np -p '{"spec":{"externalTrafficPolicy":"Local"}}'
podman unshare --rootless-netns curl -s --max-time 2 -o /dev/null -w 'control-plane: %{http_code} after %{time_total}s\n' http://$CP:30090/api/info
for i in 1 2 3; do podman unshare --rootless-netns curl -s http://$W2:30090/api/info | jq -r '"\(.pod) on \(.node)"'; done
curl -s -o /dev/null -w 'localhost: %{http_code}\n' localhost:30090/api/info
```

**Expected:**

```
control-plane: 000 after 2.000867s
web-v1-64976bd46-g8pld on lab-worker2
web-v1-64976bd46-g8pld on lab-worker2
web-v1-64976bd46-g8pld on lab-worker2
localhost: 200
```

The control-plane node drops the request (no local Pod), and lab-worker2 only ever uses its own Pod: no second hop. The last line still works because Podman's port forwarder connects to the node **from the node's own address**, and kube-proxy always sends node-local traffic cluster-wide, whatever the policy.

**Why it matters:** `Local` avoids the second hop and, on a cloud load balancer, keeps the client's source IP (with `Cluster` the forwarding node replaces it with its own). The price: a node without a ready Pod must not get traffic. Cloud load balancers handle that with a health check on every node, which Exercise 4 shows on OKE. (kind on rootless Podman doesn't show the source-IP difference: the Pods see Podman's gateway either way.)

```bash
kubectl delete -f 04-nodeport.yaml
```

## Exercise 3: Gateway API with Envoy Gateway (3.2)

**3.1 Install Envoy Gateway from the pre-pulled chart.**

```bash
ls ~/lab/charts/gateway-helm-*.tgz
helm install eg ~/lab/charts/gateway-helm-*.tgz -n envoy-gateway-system --create-namespace --wait
kubectl get crd -o name | grep -c gateway.networking.k8s.io
kubectl get crd -o name | grep -c gateway.envoyproxy.io
kubectl -n envoy-gateway-system get deploy
```

**Expected** (about 20 seconds): `gateway-helm-1.10.0.tgz`; **10** Gateway API CRDs (`gatewayclasses`, `gateways`, `httproutes`, `grpcroutes`, `referencegrants`, …) and **8** of Envoy Gateway's own (`envoyproxies`, `securitypolicies`, …); one controller Deployment, `envoy-gateway 1/1`.

**3.2 GatewayClass and Gateway (the platform team's part).**

```bash
cat 02-gateway.yaml
kubectl apply -f 02-gateway.yaml
kubectl wait --for=condition=Programmed gateway/shop --timeout=120s
kubectl get gatewayclass eg; kubectl get gateway shop
kubectl -n envoy-gateway-system get deploy,svc -l gateway.envoyproxy.io/owning-gateway-name=shop
```

**Expected** (about 10 seconds):

```
NAME   CONTROLLER                                      ACCEPTED   AGE
eg     gateway.envoyproxy.io/gatewayclass-controller   True       11s
NAME   CLASS   ADDRESS      PROGRAMMED   AGE
shop   eg      10.89.0.13   True         11s
NAME                                          READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/envoy-default-shop-5be479ca   1/1     1            1           11s
NAME                                  TYPE       CLUSTER-IP      EXTERNAL-IP   PORT(S)        AGE
service/envoy-default-shop-5be479ca   NodePort   10.96.139.252   <none>        80:30080/TCP   11s
```

For the Gateway `shop`, Envoy Gateway created an **Envoy proxy Deployment and Service** (`envoy-<namespace>-<gateway>-<hash>`): each Gateway gets its own data plane. The `EnvoyProxy` object in `02-gateway.yaml` is how the platform team tunes it: here a NodePort 30080 (mapped to the VM by kind) and the Envoy image tag that is pre-loaded into kind.

**3.3 HTTPRoute (the app team's part).**

```bash
cat 03-routes.yaml
kubectl apply -f 03-routes.yaml
kubectl get httproute web -o jsonpath='{range .status.parents[0].conditions[*]}{.type}={.status}{"\n"}{end}'
curl -s -H 'Host: shop.lab' localhost:30080/api/info | jq -r .title
curl -s -H 'Host: shop.lab' -H 'x-version: v2' localhost:30080/api/info | jq -c '{title,version}'
curl -s -H 'Host: shop.lab' localhost:30080/v2/api/info | jq -c '{title,version}'
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: other.lab' localhost:30080/
```

**Expected:**

```
Accepted=True
ResolvedRefs=True
web v1
{"title":"web v2","version":"1.1"}
{"title":"web v2","version":"1.1"}
404
```

The first request takes the 90/10 rule (so usually v1), the second matches the header rule, the third matches `/v2` and is rewritten to `/api/info`, and the last is a host no route claims.

**3.4 Measure the canary split.**

```bash
for i in $(seq 200); do curl -s -H 'Host: shop.lab' localhost:30080/api/info | jq -r .title; done | sort | uniq -c
kubectl patch httproute web --type=json -p '[{"op":"replace","path":"/spec/rules/2/backendRefs/0/weight","value":50},{"op":"replace","path":"/spec/rules/2/backendRefs/1/weight","value":50}]'
for i in $(seq 200); do curl -s -H 'Host: shop.lab' localhost:30080/api/info | jq -r .title; done | sort | uniq -c
```

**Expected** (a few seconds each):

```
    181 web v1
     19 web v2
...
    100 web v1
    100 web v2
```

Weights belong to the route rule, not to the Pods: v1 has 3 Pods and v2 has 2, yet the split follows 90/10, then 50/50. Through the plain Service `web` it would follow the Pod count (2 of 5 = 40% v2).

**How a canary rollout works in real life.** You just did one step by hand. In production the same weight change is repeated in stages:

1. **Deploy v2 next to v1, with 0% of traffic.** Both versions are fully running; nothing changes for users yet.
2. **Let internal users in first** with the `x-version: v2` header (rule 0) or the `/v2` path (rule 1), and check v2 against real backends.
3. **Send 1-10% of real traffic to v2** (rule 2's weights), then **watch** error rate, latency (p95/p99) and business signals such as checkout success, comparing v2 with v1 over the same window.
4. **If it looks healthy, step up:** 25, 50, then 100%, with a watch period at each step.
5. **If it doesn't, roll back instantly:** set v2's weight to 0. No redeploy, no Pod restarts, and only the canary slice was ever exposed.
6. **Finish:** once v2 has had 100% for a while, delete v1 (or scale it to 0); v2 becomes the new stable version.

**Argo Rollouts** and **Flagger** automate steps 3-5: they change the weights on a schedule, query metrics (for example a Prometheus error rate) at each step, and roll back on their own when a check fails. Both work with Gateway API and Istio (M10).

| Strategy | What changes | Rollback | Cost |
|---|---|---|---|
| Rolling update (M2) | Pods are replaced gradually; the share follows the Pod count | another rollout | lowest: no extra Pods |
| **Canary** | both versions run; a **weight** decides who gets v2 | weight to 0, instant | some extra Pods during the rollout |
| Blue/green | both versions run; switch 0 to 100% in one step | switch back, instant | double capacity during the switch |
| A/B test | route by **who** the user is (header, cookie), not a random share | remove the rule | answers a product question, not release safety |

Watch out for: **database changes** must work with both versions while they run side by side (expand, then contract); a random split can **bounce one user between versions** (match on a header or cookie if that matters); and with **low traffic**, 10% of very few requests isn't enough data to judge.

**3.5 Look at what Envoy was told.**

```bash
E=$(kubectl -n envoy-gateway-system get deploy -l gateway.envoyproxy.io/owning-gateway-name=shop -o jsonpath='{.items[0].metadata.name}')
kubectl -n envoy-gateway-system port-forward deploy/$E 19000:19000 &
sleep 2
curl -s localhost:19000/config_dump | jq -r '.configs[].dynamic_route_configs[]?.route_config.virtual_hosts[]?.name' | sort -u
curl -s localhost:19000/config_dump | jq -r '.configs[].dynamic_active_clusters[]?.cluster.name' | sort -u
kill %1
```

**Expected:**

```
default/shop/http/shop_lab
httproute/default/web/rule/0
httproute/default/web/rule/1
httproute/default/web/rule/2
```

One virtual host for `shop.lab` on the Gateway's `http` listener, and one Envoy **cluster** (a pool of upstream endpoints) per route rule. You never wrote Envoy configuration: the controller translated the Gateway API objects into it. The admin interface on port 19000 is the same one Istio's proxies expose in M10.

**Going further:** [gateway-map.md](gateway-map.md) follows one request through every box this exercise builds, with the YAML line behind each one. It also compares Envoy's control plane with its data plane, and shows which URL reaches v1 and v2, with `curl` and in Chrome.

## Exercise 4: Your own load balancer on OKE (3.2)

Each student gets one OCI Network Load Balancer (NLB) for this exercise. The class has a quota of 40, so delete yours at the end.

**4.1 Deploy behind an OCI Network Load Balancer.**

```bash
NS=$(oci os ns get --query data --raw-output); REG=ocir.ap-hyderabad-1.oci.oraclecloud.com
sed -e "s#<REGISTRY>#$REG/$NS#" -e "s#<NN>#$NN#" oke/web-nlb.yaml > oke/web-nlb.mine.yaml
grep -E 'image:|load-balancer-type' oke/web-nlb.mine.yaml
kubectl --context oke apply -f oke/web-nlb.mine.yaml
kubectl --context oke rollout status deploy/web
kubectl --context oke get svc web-nlb -w          # Ctrl+C when EXTERNAL-IP appears (about 20 seconds)
```

**Expected:** `EXTERNAL-IP <pending>`, then **two** addresses:

```
NAME      TYPE           CLUSTER-IP      EXTERNAL-IP                  PORT(S)        AGE
web-nlb   LoadBalancer   10.96.250.186   10.0.20.102,129.225.74.165   80:32619/TCP   20s
```

The NLB has a private IP in the load-balancer subnet and a public IP. In the Console (**Networking > Load balancers > Network load balancers**, compartment **oke-lab**) it's named `student$NN/web-nlb/<uid>`, with one listener on port 80 and all three worker nodes as backends on the NodePort (here 32619).

**4.2 Use it.**

```bash
LB=$(kubectl --context oke get svc web-nlb -o jsonpath='{.status.loadBalancer.ingress[*].ip}' | tr ' ' '\n' | grep -v '^10\.')
echo $LB
for i in $(seq 20); do curl -s http://$LB/api/info | jq -r '"\(.pod) on \(.node)"'; done | sort | uniq -c
kubectl --context oke get events --field-selector involvedObject.name=web-nlb --sort-by=.lastTimestamp
kubectl --context oke get svc web-nlb -o jsonpath='{.spec.healthCheckNodePort}{"\n"}'
```

The order of the two addresses isn't fixed, so the first command keeps the one that isn't private (`10.…`). If `curl` gets no answer, wait 15 seconds: the backends must pass their first health checks.

**Expected:** answers from both web Pods, roughly half each (measured: 11 and 9 of 20). The events show `EnsuringLoadBalancer`, `LoadBalancerSubnetSelected` ("Created a public OCI Network Load Balancer …") and `EnsuredLoadBalancer`: the **cloud-controller-manager** in OKE's managed control plane made the OCI API calls for you. Maybe also a `SyncLoadBalancerFailed … already in progress` warning: a second sync that started while the first was still running; harmless.

`healthCheckNodePort` (for example `31651`) is where the NLB checks every node. Your two Pods run on two of the three nodes; the third node answers the check with 503, so in the Console its backend shows **Critical** and the NLB status **Warning**. That's `externalTrafficPolicy: Local` working as intended: the NLB only uses nodes with a Pod.

**4.3 Whose IP does the Pod see?**

Run this right after 4.2: the readiness probes fill the log, so the last 50 lines cover only about 25 seconds.

```bash
curl -s https://ifconfig.me; echo                                   # your VM's public IP
kubectl --context oke logs -l app=web --tail=50 | grep 'GET /api/info' | tail -3
```

**Expected:** the access log lines start with your VM's public IP, for example `INFO: 129.225.85.231:43982 - "GET /api/info HTTP/1.1" 200 OK`. With `Local`, neither the NLB nor kube-proxy replaced the source address. With `Cluster`, the node that received the packet would forward it with its own address as the source (SNAT), and your IP would be lost.

**4.4 Clean up OKE.**

```bash
kubectl --context oke delete -f oke/web-nlb.mine.yaml
kubectl --context oke get svc,deploy
curl -s --max-time 5 http://$LB/api/info || echo "the NLB is gone"
```

**Expected:** `No resources found`, then `the NLB is gone` (if it still answers, wait 30 seconds and repeat the `curl`): the controller deletes the NLB within seconds of the Service. Deleting the Service is the only correct way: an NLB deleted in the Console is recreated by the controller.

## Break-fix challenge

Back on kind (`kubectl config current-context` says `kind-lab`), with the 50/50 split from 3.4:

```bash
kubectl patch svc web-v2 -p '{"spec":{"selector":{"app":"web","version":"V2"}}}'
for i in $(seq 50); do curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: shop.lab' localhost:30080/api/info; done | sort | uniq -c
```

About half the requests now fail (measured: 24 × `200`, 26 × `503`). Find out why using only `kubectl get` and `describe` on the HTTPRoute, the Service and its EndpointSlice, then fix it.

<details><summary>Hint, then the fix</summary>

The HTTPRoute's status names the problem: `kubectl get httproute web -o yaml` shows `BackendsAvailable False EndpointsNotFound`. `kubectl get endpointslices -l kubernetes.io/service-name=web-v2` shows `ENDPOINTS <unset>`, and `kubectl describe svc web-v2` shows `Selector: app=web,version=V2` with no endpoints: label values are case-sensitive, and no Pod has `version: V2`. Envoy answers its share with a `503` with an empty body.

Fix: `kubectl apply -f 01-app.yaml` (or patch the selector back to `v2`). The next request already succeeds. An empty EndpointSlice is the first thing to check whenever a Service "doesn't work".

</details>

## Clean-up

```bash
kubectl delete -f 03-routes.yaml -f 02-gateway.yaml --ignore-not-found
helm uninstall eg -n envoy-gateway-system --wait
kubectl delete ns envoy-gateway-system
kubectl get crd -o name | grep -E 'gateway.envoyproxy.io' | xargs -r kubectl delete
kubectl delete -f 01-app.yaml
kubectl get svc
kubectl get crd -o name | grep -c gateway.networking.k8s.io
```

**Expected:** this takes about 3 minutes (the namespace waits for its Pods). Only `kubernetes` is left in `kubectl get svc`, and **10** Gateway API CRDs remain: they are standard Kubernetes APIs, and M10 uses them with Istio.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Every request through the app takes 3-4 s | `localhost/web` built before 4 Dec 2026 (Redis client retried for 3.4 s) | `lab start m9`, then `kubectl rollout restart deploy/web-v1 deploy/web-v2` |
| v2 answers `"version":"1.0"` | `localhost/web:1.1` built before 4 Dec 2026 is a copy of 1.0 | same fix as above |
| `curl localhost:30080` refuses | Gateway not Programmed yet, or another Service holds 30080 | `kubectl get gateway shop`; `kubectl get svc -A \| grep 30080` |
| HTTPRoute `Accepted=False` | `parentRefs` name wrong, or the Gateway doesn't allow routes from this namespace | `kubectl describe httproute web` |
| `404` for every request | missing `Host: shop.lab` header | add `-H 'Host: shop.lab'` |
| `503` with an empty body | backend Service has no ready endpoints | `kubectl get httproute web -o yaml` (`BackendsAvailable`); `kubectl get endpointslices -l kubernetes.io/service-name=<svc>` |
| Envoy Pod `ImagePullBackOff` or slow to start | the Envoy image isn't pre-loaded into kind | `lab images`; tell the instructor |
| OKE `EXTERNAL-IP` stays `<pending>` | NLB quota reached, or the cloud controller can't create it | `kubectl --context oke describe svc web-nlb` (events) |
| OKE `curl` gets no answer | backends not healthy yet (first 15 s), or Pods not Ready | wait; `kubectl --context oke get pods` |
| `curl http://10.0.20…` hangs | you took the NLB's private IP | use the 4.2 command, which keeps the public one |
| OKE `ImagePullBackOff` | `ocir-pull` missing or expired (M2) | recreate it after `podman login` (M2 9.3, 9.5) |
