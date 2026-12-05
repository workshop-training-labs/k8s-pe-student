# M15 · API gateway: APISIX, with TLS and tokens at the front door

Outline topic 4.5, plus the integrated security lab. You put Apache APISIX in front of the shop, route to it with a plain Ingress and with APISIX's own ApisixRoute, protect the API with keys and a rate limit, and finish with the pieces of M13 and M14 at the gateway: HTTPS from a cert-manager certificate, and Keycloak tokens checked before a request reaches the app.

**Time:** about 2 hours.

Key terms: [GLOSSARY.md#m15](../GLOSSARY.md#m15)

**You need:** the kind cluster. Behind? `lab start m15`. APISIX, cert-manager and Keycloak are installed here and removed in the clean-up.

## Before you start

```bash
lab status
lab images m15                      # load this module's pre-pulled images into kind (1-3 min)
ls ~/lab/charts/apisix-*.tgz ~/lab/charts/cert-manager-*.tgz ~/lab/charts/keycloakx-*.tgz
cp -r ~/lab/course/m15 ~/lab/work/ && cd ~/lab/work/m15
kubectl create namespace gateway
kubectl create namespace shop
```

**What a gateway adds.** M9's Gateway and M10's mesh route traffic. An **API gateway** also applies **policy** at the edge: who may call (keys, tokens), how often (rate limits), over what (TLS). Apps behind it stay simple: they never see a request that failed those checks. APISIX's **Ingress Controller** watches Kubernetes objects (Ingress, ApisixRoute, ApisixConsumer, ApisixTls) and pushes the resulting configuration to APISIX; no database (etcd) is needed for that.

## Exercise 1: Install APISIX

```bash
cat apisix-values.yaml
helm install apisix ~/lab/charts/apisix-*.tgz -n gateway -f apisix-values.yaml --wait
kubectl -n gateway get pods,svc
kubectl get ingressclass
```

**Expected** (about 40 seconds):

```
NAME                                            READY   STATUS    RESTARTS   AGE
pod/apisix-6c84fd6c4d-2d2sq                     1/1     Running   0          40s
pod/apisix-ingress-controller-95c5f4f59-cvnkl   2/2     Running   0          40s
NAME                                TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)                      AGE
service/apisix-admin                ClusterIP   10.96.78.97     <none>        9180/TCP                     40s
service/apisix-control              ClusterIP   10.96.154.252   <none>        9090/TCP                     40s
service/apisix-gateway              NodePort    10.96.210.57    <none>        80:30080/TCP,443:30443/TCP   40s
service/apisix-ingress-controller   ClusterIP   10.96.43.69     <none>        8080/TCP                     40s
NAME     CONTROLLER                                    PARAMETERS                                     AGE
apisix   apisix.apache.org/apisix-ingress-controller   GatewayProxy.apisix.apache.org/apisix-config   40s
```

Two Pods: **APISIX** (the data plane, which handles every request) and the **controller**. The gateway listens on NodePorts 30080 (HTTP) and 30443 (HTTPS), which kind maps to the VM. The IngressClass `apisix` is how Ingress objects choose this controller. The Admin API (9180) is internal; its key is in the Secret `apisix-admin-credentials`, and the controller uses it.

## Exercise 2: Route to the shop

**2.1 A plain Ingress.**

```bash
cat 01-web.yaml
kubectl apply -f 01-web.yaml
kubectl -n shop rollout status deploy/web
until curl -s -o /dev/null -w '%{http_code}' -H 'Host: shop.lab' localhost:30080/ | grep -q 200; do sleep 1; done   # the first route takes a few seconds
curl -s -H 'Host: shop.lab' localhost:30080/api/info | jq '{title, pod}'
curl -s -i localhost:30080/ | grep -E '^HTTP|^Server|error_msg'
```

**Expected:**

```
deployment "web" successfully rolled out
{
  "title": "M15 behind APISIX",
  "pod": "web-6c4c5895d9-2h8zq"
}
HTTP/1.1 404 Not Found
Server: APISIX/3.21.0
{"error_msg":"404 Route Not Found"}
```

A standard Ingress, nothing APISIX-specific but `ingressClassName: apisix`. Routing is by host: `Host: shop.lab` matches; a request without it gets APISIX's 404. Later routes reach APISIX in under a second.

**Predict:** you'll add an API route with a key. Will the page at `/` need the key too?

## Exercise 3: API keys and a rate limit

**3.1 Create the key and the route.**

```bash
kubectl -n shop create secret generic partner-key --from-literal=key="$(openssl rand -hex 12)"
cat 02-api-route.yaml
kubectl apply -f 02-api-route.yaml
sleep 3; kubectl -n shop get apisixroute,apisixconsumer
```

**Expected:**

```
secret/partner-key created
apisixroute.apisix.apache.org/shop-api created
apisixconsumer.apisix.apache.org/partner created
NAME                                     HOSTS          URIS         AGE
apisixroute.apisix.apache.org/shop-api   ["shop.lab"]   ["/api/*"]   4s
NAME                                       AGE
apisixconsumer.apisix.apache.org/partner   4s
```

An **ApisixRoute** is APISIX's own route object: matches plus **plugins**. Here `key-auth` (callers must send a known key) and `limit-count` (5 requests a minute per consumer). An **ApisixConsumer** is a caller; its key comes from the Secret, so no key sits in Git.

**3.2 Call it.**

```bash
curl -s -i -H 'Host: shop.lab' localhost:30080/api/info | grep -E '^HTTP|message'
KEY=$(kubectl -n shop get secret partner-key -o jsonpath='{.data.key}' | base64 -d)
for i in $(seq 7); do curl -s -o /dev/null -w '%{http_code} ' -H 'Host: shop.lab' -H "apikey: $KEY" localhost:30080/api/info; done; echo
curl -s -D- -o /dev/null -H 'Host: shop.lab' -H "apikey: $KEY" localhost:30080/api/info | grep -iE '^HTTP|^x-ratelimit'
curl -s -i -H 'Host: shop.lab' -H 'apikey: wrong' localhost:30080/api/info | grep -E '^HTTP|message'
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: shop.lab' localhost:30080/
```

**Expected:**

```
HTTP/1.1 401 Unauthorized
{"message":"Missing API key in request"}
200 200 200 200 200 429 429
HTTP/1.1 429 Too Many Requests
X-RateLimit-Limit: 5
X-RateLimit-Remaining: 0
X-RateLimit-Reset: 59.91
HTTP/1.1 401 Unauthorized
{"message":"Invalid API key in request"}
200
```

No key: 401. A good key: five calls, then 429 until the minute is over (the headers tell the caller when). A wrong key: 401 with a different message. The page `/` is a different route (the Ingress) and stays open. The web app saw none of the refused requests.

## Exercise 4: Integrated security: TLS and tokens at the gateway

**4.1 HTTPS with a cert-manager certificate** (the lab CA from M13).

```bash
helm install cert-manager ~/lab/charts/cert-manager-*.tgz -n cert-manager --create-namespace --set crds.enabled=true --wait
cat 03-tls.yaml
kubectl apply -f 03-tls.yaml
kubectl -n shop wait --for=condition=Ready certificate/shop-tls --timeout=60s
kubectl -n cert-manager get secret lab-root-ca -o jsonpath='{.data.ca\.crt}' | base64 -d > lab-root-ca.crt
kubectl -n shop get apisixtls
curl -s -o /dev/null -w '%{http_code} HTTP/%{http_version}\n' --cacert lab-root-ca.crt --resolve shop.lab:30443:127.0.0.1 https://shop.lab:30443/
curl -s -o /dev/null --resolve shop.lab:30443:127.0.0.1 https://shop.lab:30443/; echo "exit $?"
echo | openssl s_client -connect 127.0.0.1:30443 -servername shop.lab 2>/dev/null | openssl x509 -noout -issuer -ext subjectAltName
```

**Expected** (cert-manager takes 10 seconds to 1.5 minutes):

```
certificate.cert-manager.io/shop-tls condition met
NAME       SNIS           SECRET NAME   SECRET NAMESPACE   AGE
shop-tls   ["shop.lab"]   shop-tls      shop               0s
200 HTTP/2
exit 60
issuer=CN=K8s PE Lab Root CA
X509v3 Subject Alternative Name: critical
    DNS:shop.lab
```

An **ApisixTls** hands the certificate Secret to APISIX, which picks the certificate by the name the client asks for (SNI) and follows the Secret, so renewals need no restart (unlike M13's nginx). With the lab CA, curl trusts it (and speaks HTTP/2); without, exit 60.

**4.2 Keycloak** (as in M14, but reached at its in-cluster address).

```bash
kubectl create namespace identity
kubectl -n identity create secret generic kc-admin --from-literal=password="$(openssl rand -hex 10)"
cat keycloak-values.yaml
helm install keycloak ~/lab/charts/keycloakx-*.tgz -n identity -f keycloak-values.yaml
kubectl -n identity rollout status statefulset/keycloak-keycloakx --timeout=300s
KC="kubectl -n identity exec -i keycloak-keycloakx-0 -- /opt/keycloak/bin/kcadm.sh"
$KC config credentials --server http://localhost:8080 --realm master --user admin \
  --password "$(kubectl -n identity get secret kc-admin -o jsonpath='{.data.password}' | base64 -d)"
$KC create realms -s realm=shop -s enabled=true
$KC create clients -r shop -s clientId=shop-cli -s publicClient=true -s directAccessGrantsEnabled=true -s standardFlowEnabled=false
$KC create users -r shop -s username=alice -s enabled=true -s email=alice@shop.lab -s emailVerified=true -s firstName=Alice -s lastName=Admin
$KC set-password -r shop --username alice --new-password Shop-alice-2026
```

**Expected** (Keycloak is Ready in 25 to 60 seconds):

```
statefulset rolling update complete 1 pods at revision keycloak-keycloakx-…
Logging into http://localhost:8080 as user admin of realm master
Created new realm with id 'shop'
Created new client with id 'c6c1ca8a-…'
Created new user with id '2da85765-…'
```

This time Alice is a local Keycloak user (no LDAP), and the client `shop-cli` is public: it stands for a command-line tool that asks for a token.

**4.3 Require a token at the gateway.** A token's issuer must match what APISIX expects, so you get the token from inside the cluster, through a toolbox Pod, at the same address APISIX uses.

```bash
kubectl -n shop run toolbox --image=docker.io/curlimages/curl:latest -- sleep infinity
kubectl -n shop wait --for=condition=Ready pod/toolbox --timeout=60s
KCURL=http://keycloak-keycloakx-http.identity.svc/realms/shop
TOKEN=$(kubectl -n shop exec toolbox -- curl -s -X POST $KCURL/protocol/openid-connect/token \
  -d grant_type=password -d client_id=shop-cli -d username=alice -d password=Shop-alice-2026 | jq -r .access_token)
echo "token is ${#TOKEN} characters"
echo "$TOKEN" | cut -d. -f2 | tr '_-' '/+' | base64 -d 2>/dev/null | jq '{iss, azp, preferred_username, exp: (.exp|todate)}'
cat 04-jwt-route.yaml
kubectl apply -f 04-jwt-route.yaml
sleep 3
H="--cacert lab-root-ca.crt --resolve shop.lab:30443:127.0.0.1"
curl -s -o /dev/null -w 'no token: %{http_code}\n' $H https://shop.lab:30443/api/info
curl -s -o /dev/null -w 'API key: %{http_code}\n' $H -H "apikey: $KEY" https://shop.lab:30443/api/info
curl -s $H -H "Authorization: Bearer $TOKEN" https://shop.lab:30443/api/info | jq -r .title
curl -s -o /dev/null -w 'tampered: %{http_code}\n' $H -H "Authorization: Bearer ${TOKEN%?????}AAAAA" https://shop.lab:30443/api/info
kubectl -n gateway logs deploy/apisix --tail=20 | grep -o 'OIDC introspection failed: [^,]*' | tail -1
curl -s -D- -o /dev/null $H https://shop.lab:30443/api/info | grep -iE '^HTTP|^www-auth'
```

**Expected:**

```
token is 1299 characters
{
  "iss": "http://keycloak-keycloakx-http.identity.svc/realms/shop",
  "azp": "shop-cli",
  "preferred_username": "alice",
  "exp": "2026-12-04T01:23:37Z"
}
apisixroute.apisix.apache.org/shop-api configured
no token: 401
API key: 401
M15 behind APISIX
tampered: 401
OIDC introspection failed: jwt signature verification failed: Verification failed
HTTP/2 401
www-authenticate: Bearer realm="apisix"
```

The same route, a different plugin: `openid-connect` in `bearer_only` mode checks the token's signature against Keycloak's public keys (`use_jwks`), and its issuer and expiry. The API key no longer works; a valid token does; changing five characters breaks the signature. The app code didn't change at all: that's the point of a gateway. The request now passed through TLS (M13) and token validation (M14) before reaching the Pod.

**Predict:** the token expires in 5 minutes. What does the same curl return in 6 minutes?

## Break-fix challenge

```bash
kubectl -n shop patch ingress web --type=merge -p '{"spec":{"ingressClassName":"nginx"}}'
```

**Symptom:** `curl -s -H 'Host: shop.lab' localhost:30080/` returns `{"error_msg":"404 Route Not Found"}`. The Pods are fine. Find out why, and fix it.

<details><summary>Hint</summary>

Which controller is supposed to read this Ingress? `kubectl -n shop get ingress web` and `kubectl get ingressclass`.

</details>

<details><summary>Answer</summary>

```
NAME   CLASS   HOSTS      ADDRESS   PORTS   AGE
web    nginx   shop.lab             80      18m
```

The Ingress asks for class `nginx`, which no controller in this cluster serves, so nothing reads it: no error, no events (`kubectl describe` shows `Events: <none>`). APISIX removed the route. Fix:

```bash
kubectl -n shop patch ingress web --type=merge -p '{"spec":{"ingressClassName":"apisix"}}'
```

The page is back at once (200).

</details>

## Clean-up

```bash
unset TOKEN KEY KC KCURL H
kubectl -n shop delete pod toolbox --now
helm uninstall keycloak -n identity --wait
helm uninstall cert-manager -n cert-manager --wait
helm uninstall apisix -n gateway --wait
kubectl delete clusterissuer selfsigned lab-ca
kubectl delete namespace shop identity cert-manager gateway
kubectl get crd -o name | grep -E 'cert-manager.io|apisix.apache.org' | xargs -r kubectl delete
```

**Expected** (about 50 seconds): Helm reports that it kept the CRDs ("kept due to the resource policy"); the last line deletes the cert-manager and APISIX ones. The Gateway API CRDs stay: other modules use them. Never delete CRDs like this on a shared cluster.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `jq: parse error` right after 2.1 | the first route hadn't reached APISIX | run the `until curl …` line, then curl again |
| `404 Route Not Found` with the right host | wrong `ingressClassName`, or missing `Host: shop.lab` | see the break-fix |
| `Missing API key` with a key | header name is `apikey`, not `Authorization` | `-H "apikey: $KEY"` |
| 429 at once | the 5-per-minute budget is used up | wait for `X-RateLimit-Reset` seconds |
| 401 with a fresh token | token from `localhost` (issuer mismatch) or older than 5 minutes | get it through the toolbox Pod again |
| `curl: (60)` | lab-root-ca.crt missing or from an older run | rerun the `kubectl … lab-root-ca …` line |
| Keycloak Pod not Ready after 5 minutes | not enough memory | `kubectl -n identity describe pod keycloak-keycloakx-0` |
