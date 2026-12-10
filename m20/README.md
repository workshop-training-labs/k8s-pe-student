# M20 · Capstone: how the tools fit together

All outline topics, and the course overview's "How the tools fit together". No new tools today: you assemble what you built in M1 to M19 into one path from code to a user's request, release a new version through it, watch it, deliver the same chart to OKE, and fix three incidents.

**Time:** 75 minutes for the core (Exercises 0, 2, 3, 4 and incident 7.1). Exercises 1, 5, 6 and incidents 7.2-7.3 are optional: do them if you have time, or after the course.

Key terms: [GLOSSARY.md#m20](../GLOSSARY.md#m20)

**You need:** your VM, the OKE context `oke`, the OCIR repos from M2 and M18 (`student$NN/web`, `student$NN/charts/shop`) and `~/lab/work/m19/shop-deploy/` from M19 (the setup recreates it if missing). Run `lab start m20` first: it installs the platform (about 3 minutes).

## The picture

```
 code ──podman build──► image ──push──► OCIR ──────────────────────────────┐
                                                                            │
 chart (M18) ──git push──► Gitea ──pull──► Argo CD (M19) ──sync──► kind / OKE
                                                                            │
 user ──HTTPS──► APISIX (M15) ──token check── Keycloak (M14)                │
                   │  TLS from cert-manager (M13)                           ▼
                   └──────────────► Service ──► web Pods (HPA, M7) ──► Redis
                                                    │
                                     stdout ──► Fluent Bit (M17) ──► log backend
```

| Step | Tool | Module |
|---|---|---|
| Build and store the app | Podman, OCIR | M2 |
| Package it | Helm chart | M18 |
| Deliver it from Git | Gitea, Argo CD | M19 |
| Let users in safely | APISIX, Keycloak, cert-manager | M13-M15 |
| Keep it running and scaled | probes, rollouts, HPA, PDBs | M3, M5, M7 |
| See what happened | Fluent Bit, logs | M17 |
| Run it in the cloud | OKE, OCIR | M2, M4, M9, M18 |

## Exercise 0: The platform

```bash
lab start m20
lab status
cp -r ~/lab/course/m20 ~/lab/work/ && cd ~/lab/work/m20
kubectl get pods -A --no-headers | awk '{print $1}' | sort | uniq -c
```

**Expected** (`lab start m20` about 150 seconds; its last lines):

```
  - installing argocd
  - shop chart into ~/lab/work/m19/shop-deploy (from m18/solution)
Catch-up finished: kind-lab, 4 nodes Ready.
Ready for m20.
…
      6 argocd
      3 cert-manager
      2 gateway
      1 git
      1 identity
     15 kube-system
      1 local-path-storage
      5 logging
```

`logging` is the 4 Fluent Bit agents (one per node) plus the sink.

`lab start m20` put the platform in place the way you did by hand in M13 to M19. Your job today is the **wiring** and the **delivery**.

## Exercise 1 (optional): Predict the path

Before you touch anything, fill in this table on paper, then check it as you go.

| Question | Your answer |
|---|---|
| A user calls `https://shop.lab:30443/api/info` without a token. Which component answers, with what code? | |
| Which component decides that 3 web Pods run instead of 1? | |
| You `kubectl scale` the web Deployment to 5. What happens within a minute, and why? | |
| A web Pod crashes and is replaced. Where can you still read its last request? | |
| Where does the Redis password come from, and does an upgrade change it? | |

*(The answers are in the notes, and the exercises show each one.)*

## Exercise 2: Deliver the shop from Git

**2.1 Push the deploy repo to this Gitea.**

```bash
GITPW=$(kubectl -n git get secret git-student -o jsonpath='{.data.password}' | base64 -d)
kubectl -n git port-forward svc/gitea 3000:3000 >/dev/null &
sleep 2
git config --global user.name >/dev/null || { git config --global user.name student; git config --global user.email student@shop.lab; }
cd ~/lab/work/m19/shop-deploy
[ -d .git ] || { git init -q -b main && git add . && git commit -qm "shop chart"; }
git remote remove origin 2>/dev/null; git remote add origin http://localhost:3000/student/shop-deploy.git
git config credential.helper 'cache --timeout=10800'
echo "Git user: student   Git password: $GITPW"
git push -u origin main
cd ~/lab/work/m20
```

**Expected:** Git asks for the username and password once (from the echo line), then:

```
To http://localhost:3000/student/shop-deploy.git
 * [new branch]      main -> main
branch 'main' set up to track 'origin/main'.
```

**2.2 One Application, fully automated.**

```bash
export ARGOCD_OPTS="--port-forward --port-forward-namespace argocd --plaintext"   # as in M19
argocd login --username admin \
  --password "$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"
cat 02-app.yaml
kubectl apply -f 02-app.yaml
argocd app wait shop-dev --sync --health --timeout 240 | grep -E '^Sync Status|^Health Status'
kubectl -n shop-dev get deploy,svc,secret -l app.kubernetes.io/instance=shop
```

**Expected** (about 25 seconds):

```
'admin:login' logged in successfully
Context 'port-forward' updated
application.argoproj.io/shop-dev created
Sync Status:        Synced to main (247becd)
Health Status:      Healthy
NAME                         READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/shop-redis   1/1     1            1           8s
deployment.apps/shop-web     1/1     1            1           8s

NAME                 TYPE        CLUSTER-IP     EXTERNAL-IP   PORT(S)    AGE
service/shop-redis   ClusterIP   10.96.64.63    <none>        6379/TCP   8s
service/shop-web     ClusterIP   10.96.152.38   <none>        80/TCP     8s

NAME                TYPE     DATA   AGE
secret/shop-redis   Opaque   1      8s
```

`--sync --health` waits for both: with `--health` alone the wait can return while the PreSync hook still runs and nothing is deployed yet. The Application has M19's `ignoreDifferences` on the Redis Secret already, and `automated` sync from the start. `releaseName: shop` in the Application keeps the names from M18; without it the release would be named after the Application (`shop-dev`).

## Exercise 3: Release 1.1 through the whole path

**3.1 The image.** In a real pipeline CI builds and pushes; here the 1.1 image is already in kind (`lab start m20` built it, as in M5). Check:

```bash
podman exec lab-control-plane crictl images | grep 'localhost/web'
```

**Expected:**

```
localhost/web                                   1.0                  560f1aed03755       148MB
localhost/web                                   1.1                  f7929a1dca067       148MB
```

**3.2 The release is a commit.**

```bash
cd ~/lab/work/m19/shop-deploy
sed -i 's/^appVersion: .*/appVersion: "1.1"/; s/^version: .*/version: 0.2.0/' shop/Chart.yaml
git commit -qam "release web 1.1 (chart 0.2.0)" && git push -q
cd ~/lab/work/m20
argocd app get shop-dev --refresh >/dev/null
until [ "$(kubectl -n shop-dev get deploy shop-web -o jsonpath='{.spec.template.spec.containers[0].image}')" = "localhost/web:1.1" ]; do sleep 2; done
kubectl -n shop-dev rollout status deploy/shop-web --timeout=120s
kubectl get --raw "/api/v1/namespaces/shop-dev/services/shop-web:80/proxy/api/info" | jq -c '{version, pod, title}'
argocd app history shop-dev | tail -2
```

**Expected** (about 15 seconds from the push to the new Pod spec):

```
Waiting for deployment "shop-web" rollout to finish: 1 old replicas are pending termination...
deployment "shop-web" successfully rolled out
{"version":"1.1","pod":"shop-web-75d6686f75-gq2lr","title":"Shop (dev)"}
0       2026-12-04 18:02:37 +0530 IST  main (247becd)
1       2026-12-04 18:02:58 +0530 IST  main (79cc30b)
```

The migrate hook ran first (PreSync), the rollout replaced the Pod behind readiness, the API reports version 1.1, and the history has a new entry tied to the commit SHA. Nobody ran `kubectl` or `helm` against the cluster to release.

## Exercise 4: The front door

```bash
cat 01-edge.yaml
kubectl apply -f 01-edge.yaml
kubectl -n shop-dev wait --for=condition=Ready certificate/shop-tls --timeout=90s
kubectl -n cert-manager get secret lab-root-ca -o jsonpath='{.data.ca\.crt}' | base64 -d > lab-root-ca.crt
H="--cacert lab-root-ca.crt --resolve shop.lab:30443:127.0.0.1"
sleep 3
curl -s -o /dev/null -w 'page: %{http_code}\n' $H https://shop.lab:30443/
curl -s -o /dev/null -w 'api, no token: %{http_code}\n' $H https://shop.lab:30443/api/info
kubectl -n shop-dev run toolbox --image=docker.io/curlimages/curl:latest -- sleep infinity
kubectl -n shop-dev wait --for=condition=Ready pod/toolbox --timeout=60s
TOKEN=$(kubectl -n shop-dev exec toolbox -- curl -s -X POST \
  http://keycloak-keycloakx-http.identity.svc/realms/shop/protocol/openid-connect/token \
  -d grant_type=password -d client_id=shop-cli -d username=alice -d password=Shop-alice-2026 | jq -r .access_token)
curl -s $H -H "Authorization: Bearer $TOKEN" https://shop.lab:30443/api/info | jq -c '{title, version: .version}'
```

**Expected:**

```
certificate.cert-manager.io/shop-tls created
apisixtls.apisix.apache.org/shop-tls created
apisixroute.apisix.apache.org/shop created
certificate.cert-manager.io/shop-tls condition met
page: 200
api, no token: 401
pod/toolbox created
pod/toolbox condition met
{"title":"Shop (dev)","version":"1.1"}
```

The token lasts 5 minutes: if a later step gives 401, run the `TOKEN=…` line again.

The page is public; the API needs Alice's token; TLS comes from the lab CA. The edge objects (Certificate, ApisixTls, ApisixRoute) are applied by hand here. In a real platform they'd sit in the deploy repo next to the chart, and Argo CD would deliver them too. **Discuss:** which team owns which file?

## Exercise 5 (optional): Watch it

**5.1 One request, two log lines.**

```bash
for i in $(seq 5); do curl -s -o /dev/null $H -H "Authorization: Bearer $TOKEN" "https://shop.lab:30443/api/info?trace=capstone-$i"; done
sleep 10
kubectl -n logging logs deploy/log-sink | grep 'capstone-3' | jq -c '{ns: .kubernetes.namespace_name, pod: .kubernetes.pod_name, log: (.log // .message)[0:90]}'
```

**Expected:**

```
{"ns":"shop-dev","pod":"shop-web-75d6686f75-gq2lr","log":"INFO:     10.244.1.158:45006 - \"GET /api/info?trace=capstone-3 HTTP/1.1\" 200 OK"}
{"ns":"gateway","pod":"apisix-6c84fd6c4d-zppbd","log":"10.89.0.1 - - [04/Dec/2026:12:33:53 +0000] shop.lab:30443 \"GET /api/info?trace=capstone-3 HTTP/2.0\" 200 278 0."}
```

Two records for one request: APISIX in `gateway` (HTTP/2 from you, status 200) and the `shop-web` Pod in `shop-dev` (HTTP/1.1 from the gateway). The order depends on which agent flushed first. Times in the logs are UTC (M17).

**5.2 Self-heal, once more.**

```bash
kubectl -n shop-dev scale deploy/shop-web --replicas=5
sleep 20; kubectl -n shop-dev get deploy shop-web
```

**Expected:**

```
deployment.apps/shop-web scaled
NAME       READY   UP-TO-DATE   AVAILABLE   AGE
shop-web   1/1     1            1           106s
```

Back to 1 replica (values-dev.yaml): self-heal. Check your Exercise 1 answer.

## Exercise 6 (optional): The same chart on OKE

```bash
NS=$(oci os ns get --query data --raw-output)
REG=ocir.ap-hyderabad-1.oci.oraclecloud.com
read -rsp 'Auth token: ' TOKEN_OCIR; echo
printf '%s' "$TOKEN_OCIR" | helm registry login "$REG" -u "$NS/Training/train-user$NN" --password-stdin; unset TOKEN_OCIR
helm show chart oci://$REG/$NS/student$NN/charts/shop --version 0.1.0 | grep -E '^(version|appVersion)'
helm --kube-context oke install shop oci://$REG/$NS/student$NN/charts/shop --version 0.1.0 \
  -n student$NN --no-hooks \
  --set web.image.repository=$REG/$NS/student$NN/web --set 'imagePullSecrets[0].name=ocir-pull' \
  --set redis.enabled=false --set web.title="Shop on OKE (capstone)"
kubectl --context oke rollout status deploy/shop-web
kubectl --context oke logs -l app.kubernetes.io/component=web --tail=3
helm --kube-context oke uninstall shop -n student$NN
```

Already logged in to Helm from M18 (the login survives reboots)? Skip the three login lines.

**Expected:** `appVersion: "1.0"` and `version: 0.1.0` pulled from OCIR; `STATUS: deployed`; the rollout finishes in about 10 seconds with two Pods Running on different OKE nodes; the logs show `Uvicorn running on http://0.0.0.0:8080` and `GET /healthz ... 200 OK` (readiness uses `/healthz` because Redis is off, see M18 6.4); then `release "shop" uninstalled`. The same chart and the same image ran on a laptop-sized kind cluster and on a managed cloud cluster; only values changed. (Argo CD could deliver to OKE too, as a second destination cluster: `argocd cluster add`.)

## Exercise 7: Three incidents

7.1 is part of the core; 7.2 and 7.3 are optional. Each starts with a command that breaks something, the way a bad commit or a mistake would. Write down your diagnosis before you open the answer.

**7.1 "The API is down after the last release."**

```bash
cd ~/lab/work/m19/shop-deploy
sed -i 's/targetPort: http/targetPort: 8081/' shop/templates/web-service.yaml
git commit -qam "service: use the new port" && git push -q; cd ~/lab/work/m20
argocd app get shop-dev --refresh >/dev/null; sleep 15
curl -s -o /dev/null -w '%{http_code}\n' $H -H "Authorization: Bearer $TOKEN" https://shop.lab:30443/api/info
```

<details><summary>Answer</summary>

```
502
```

`502` from APISIX. Argo CD says `Synced` and `Healthy`: the Deployment is fine, so health checks pass. The EndpointSlice shows the port, where nothing listens (M9):

```bash
argocd app get shop-dev | grep -E '^Sync Status|^Health Status'
kubectl -n shop-dev get endpointslices -l kubernetes.io/service-name=shop-web
```

```
Sync Status:        Synced to main (64d39e8)
Health Status:      Healthy
NAME             ADDRESSTYPE   PORTS   ENDPOINTS      AGE
shop-web-nrpfc   IPv4          8081    10.244.2.211   61s
```

The fix is a revert in Git, not a `kubectl edit` (self-heal would undo that):

```bash
cd ~/lab/work/m19/shop-deploy && git revert --no-edit HEAD && git push -q && cd ~/lab/work/m20
argocd app get shop-dev --refresh >/dev/null; sleep 15
curl -s -o /dev/null -w 'after revert: %{http_code}\n' $H -H "Authorization: Bearer $TOKEN" https://shop.lab:30443/api/info
```

`after revert: 200`.

Lesson: "Synced and Healthy" means "equal to Git and Pods are ready", not "the service works". Keep an end-to-end check (the chart's `helm test`, or a synthetic request through the gateway).

</details>

**7.2 (optional) "Alice gets 401 with a fresh token."**

```bash
kubectl -n identity port-forward svc/keycloak-keycloakx-http 8085:80 >/dev/null &
sleep 2
TOKEN2=$(curl -s -X POST localhost:8085/realms/shop/protocol/openid-connect/token \
  -d grant_type=password -d client_id=shop-cli -d username=alice -d password=Shop-alice-2026 | jq -r .access_token)
curl -s -o /dev/null -w '%{http_code}\n' $H -H "Authorization: Bearer $TOKEN2" https://shop.lab:30443/api/info
```

<details><summary>Answer</summary>

```
401
```

Decode it: `echo "$TOKEN2" | cut -d. -f2 | tr '_-' '/+' | base64 -d 2>/dev/null | jq .iss` shows `http://localhost:8085/realms/shop`, but APISIX trusts `http://keycloak-keycloakx-http.identity.svc/realms/shop` (M15). Same realm, same keys, different issuer, so the token is refused. Fix: get tokens from the address the gateway knows (the toolbox Pod), or set a fixed public hostname in Keycloak (`KC_HOSTNAME`) that both sides use. Stop the port-forward: `pkill -f '[p]ort-forward svc/keycloak'`.

</details>

**7.3 (optional) "The logs stopped."**

```bash
kubectl -n logging scale deploy/log-sink --replicas=0
for i in $(seq 3); do curl -s -o /dev/null $H -H "Authorization: Bearer $TOKEN" "https://shop.lab:30443/api/info?trace=lost-$i"; done
kubectl -n logging logs ds/fluent-bit --tail=5
```

<details><summary>Answer</summary>

```
[2026/12/04 12:34:57.472] [error] [engine] chunk '1-1796387685.701694715.flb' cannot be retried: task_id=0, input=tail.0 > output=forward.0
[2026/12/04 12:35:01.472] [error] [output:forward:forward.0] no upstream connections available
[2026/12/04 12:35:05.472] [ warn] [engine] failed to flush chunk '1-1796387704.827535168.flb', retry in 9 seconds: task_id=0, input=tail.0 > output=forward.0 (out_id=0)
```

The backend is gone, so the agents can't deliver. Bring the sink back:

```bash
kubectl -n logging scale deploy/log-sink --replicas=1
kubectl -n logging rollout status deploy/log-sink
sleep 60; kubectl -n logging logs deploy/log-sink | grep -c lost-
```

`0`: the `lost-` requests never arrive, just as in M17's break-fix. With memory buffering and the chart's retry limit, a chunk that `cannot be retried` is dropped. The application ran fine the whole time; only its logs are gone, and nobody noticed. Lessons: alert on the pipeline itself (`fluentbit_output_errors_total`, `fluentbit_output_retries_failed_total`, or the backend's ingestion rate), not only on the apps; for logs you can't lose, use `storage.type filesystem` and a higher `Retry_Limit`.

</details>

## Wrap-up

Go back to your Exercise 1 table and correct it. Then, in two sentences each: what would you automate first in your own platform, and what would you keep as a manual, reviewed step?

## Clean-up

```bash
kubectl -n shop-dev delete -f 01-edge.yaml; kubectl -n shop-dev delete pod toolbox --now
argocd app delete shop-dev --cascade --yes --wait
argocd logout port-forward
pkill -f '[k]ubectl.*port-forward' || true
helm uninstall argocd -n argocd --wait; helm uninstall fluent-bit -n logging; helm uninstall keycloak -n identity
helm uninstall apisix -n gateway; helm uninstall cert-manager -n cert-manager
kubectl delete clusterissuer selfsigned lab-ca
kubectl delete namespace argocd logging identity gateway cert-manager git shop-dev
kubectl get crd -o name | grep -E 'argoproj.io|cert-manager.io|apisix.apache.org' | xargs -r kubectl delete
helm registry logout ocir.ap-hyderabad-1.oci.oraclecloud.com; unset TOKEN TOKEN2 GITPW H ARGOCD_OPTS
```

**Expected** (about a minute; shortened): `application 'shop-dev' deleted`, five `release "…" uninstalled` lines, Helm's notes about CRDs it keeps (`These resources were kept due to the resource policy`), two ClusterIssuers and seven namespaces deleted, then the CRDs. (`helm registry logout` says it isn't logged in if you skipped Exercise 6.)

Or reset the whole kind cluster to the course baseline in one go: `lab cluster`.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `lab start m20` stops at Keycloak | not enough memory, or the Pod was still starting | run `lab start m20` again: it skips what is done |
| `argocd …`: `server address unspecified` | `ARGOCD_OPTS` not set in this shell | `export ARGOCD_OPTS="--port-forward --port-forward-namespace argocd --plaintext"` |
| `git commit`: `empty ident name` | no Git author | `git config --global user.name student; git config --global user.email student@shop.lab` |
| 401 in Ex 5 or 7 with a token that worked before | the token expired (5 minutes) | run the `TOKEN=…` line from Exercise 4 again |
| `argocd app wait` times out on Progressing | the 1.1 image isn't in kind | `lab start m20` again (loads both images) |
| 404 from APISIX for shop.lab | ApisixRoute backend name doesn't match the Service | `kubectl -n shop-dev get svc`; `serviceName` must be `shop-web` (`releaseName: shop` in 02-app.yaml) |
| 401 with a fresh token | issuer mismatch or older than 5 minutes | Exercise 7.2 |
| `helm show chart oci://…`: not found | chart 0.1.0 wasn't pushed in M18 | M18 Exercise 6.1-6.3 |
| OKE Pod `ImagePullBackOff` | missing `ocir-pull` or wrong repo path | M2 9.5 |
