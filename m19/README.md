# M19 · GitOps with Argo CD: Git is the only way in

Outline topics 5.3 to 5.7. You run a Git server in the cluster, put the M18 shop chart in it, and let Argo CD deliver it. Then you see the GitOps rules at work: changes go in through Git, hand edits are reverted, drift is visible, rollback is a `git revert`, and an AppProject limits what a team can deploy where.

**Time:** about 2 hours 30 minutes.

Key terms: [GLOSSARY.md#m19](../GLOSSARY.md#m19)

**You need:** the baseline plus the shop chart from M18 in `~/lab/work/m18/shop/`. Behind? `lab start m19` (it puts the finished chart there). Gitea and Argo CD are installed here and removed in the clean-up.

## Before you start

**Starting state:** kind cluster `lab`, `localhost/web:1.0` loaded, Metrics Server running, `~/lab/work/m18/shop/` present.

```bash
lab status
lab images m19                       # Argo CD, Redis and Gitea images into kind (about 3 min)
ls ~/lab/charts/argo-cd-*.tgz ~/lab/work/m18/shop/Chart.yaml
cp -r ~/lab/course/m19 ~/lab/work/ && cd ~/lab/work/m19
```

**Push vs pull.** In M18 *you* ran `helm upgrade`: a **push** model. Whoever holds the kubeconfig can change the cluster, and nobody can tell from Git what is really running. In **GitOps** a controller inside the cluster **pulls** the desired state from Git and keeps the cluster equal to it. Git becomes the audit log, review happens in pull requests, and no CI system needs cluster credentials.

## Exercise 1: A Git server and the deploy repository

**1.1 Gitea.**

```bash
kubectl create namespace git
cat 01-gitea.yaml
kubectl apply -f 01-gitea.yaml
kubectl -n git rollout status deploy/gitea --timeout=180s
GITPW=$(openssl rand -hex 10)
kubectl -n git exec deploy/gitea -- gitea admin user create --username student --password "$GITPW" \
  --email student@shop.lab --admin --must-change-password=false
kubectl -n git port-forward svc/gitea 3000:3000 >/dev/null &
sleep 2
curl -s -u "student:$GITPW" -X POST -H 'Content-Type: application/json' \
  -d '{"name":"shop-deploy","private":false,"default_branch":"main"}' \
  localhost:3000/api/v1/user/repos | jq -r .clone_url
```

**Expected** (about 20 seconds):

```
deployment "gitea" successfully rolled out
New user 'student' has been successfully created!
http://localhost:3000/student/shop-deploy.git
```

The repository is public inside the cluster, so Argo CD needs no credentials to read it; a real repo would be private, with a read-only deploy key or token stored as an Argo CD repository Secret. Gitea builds the clone URL from the address you asked on (`localhost:3000`, through the port-forward). Argo CD uses the in-cluster name, `http://gitea.git.svc:3000/student/shop-deploy.git`: the same repository.

**1.2 Push the chart.**

```bash
git config --global user.name "student"; git config --global user.email "student@shop.lab"
mkdir -p ~/lab/work/m19/shop-deploy && cd ~/lab/work/m19/shop-deploy
git init -q -b main
cp -r ~/lab/work/m18/shop .
git add . && git commit -qm "shop chart 0.1.0 from M18"
git remote add origin http://localhost:3000/student/shop-deploy.git
git config credential.helper 'cache --timeout=10800'
echo "Git user: student   Git password: $GITPW"
git push -u origin main
cd ~/lab/work/m19
```

**Expected:** Git asks for the username and password once (paste them from the echo line; the credential cache keeps them for 3 hours), then:

```
To http://localhost:3000/student/shop-deploy.git
 * [new branch]      main -> main
branch 'main' set up to track 'origin/main'.
```

Nothing secret is written into the repository or into `.git/config`. The first line gives your commits an author: without it, `git commit` stops with `empty ident name … not allowed`.

## Exercise 2: Install Argo CD and log in

```bash
cat argocd-values.yaml
helm install argocd ~/lab/charts/argo-cd-*.tgz -n argocd --create-namespace -f argocd-values.yaml --wait
kubectl -n argocd get pods
export ARGOCD_OPTS="--port-forward --port-forward-namespace argocd --plaintext"
argocd login --username admin \
  --password "$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"
argocd version --short
```

**Expected** (about 80 seconds):

```
NAME                                                READY   STATUS      RESTARTS   AGE
argocd-application-controller-0                     1/1     Running     0          53s
argocd-applicationset-controller-85f5b4bf9b-l82d7   1/1     Running     0          54s
argocd-redis-b5c67fddd-ntfhn                        1/1     Running     0          53s
argocd-redis-secret-init-55skn                      0/1     Completed   0          76s
argocd-repo-server-66b9d66fcc-lzqsx                 1/1     Running     0          53s
argocd-server-5dcb577f4c-knc8h                      1/1     Running     0          53s
'admin:login' logged in successfully
Context 'port-forward' updated
argocd: v3.6.4+79451a9
argocd-server: v3.6.4
```

`ARGOCD_OPTS` makes every `argocd` command open its own short port-forward to the API server: keep it set in this shell. (A `kubectl port-forward` to port 8080 works for the browser, but the CLI's gRPC connection made kubectl drop that forward in testing: `lost connection to pod`.) For the web UI, run `kubectl -n argocd port-forward svc/argocd-server 8080:80 >/dev/null &` and open `http://localhost:8080`.

Four parts matter. The **API server** serves the UI, the CLI and webhooks. The **repo-server** clones Git and renders manifests (plain YAML, Kustomize or Helm: it runs `helm template`). The **application-controller** compares the rendered manifests with the cluster and syncs. **Redis** caches. The web UI (user `admin`, the same password) shows the same Applications as the CLI.

## Exercise 3: The first Application, synced by hand

```bash
cat 02-app-dev.yaml
kubectl apply -f 02-app-dev.yaml
sleep 10
argocd app get shop-dev
argocd app diff shop-dev | head -20
```

**Expected** (shortened):

```
Name:               argocd/shop-dev
Project:            default
Server:             https://kubernetes.default.svc
Namespace:          shop-dev
URL:                https://localhost/applications/shop-dev
Source:
- Repo:             http://gitea.git.svc:3000/student/shop-deploy.git
  Target:           main
  Path:             shop
  Helm Values:      values-dev.yaml
SyncWindow:         Sync Allowed
Sync Policy:        Manual
Sync Status:        OutOfSync from main (f1a9053)
Health Status:      Missing

GROUP  KIND        NAMESPACE  NAME        STATUS     HEALTH   HOOK  MESSAGE
       ConfigMap   shop-dev   shop-web    OutOfSync  Missing
       Secret      shop-dev   shop-redis  OutOfSync  Missing
       Service     shop-dev   shop-redis  OutOfSync  Missing
       Service     shop-dev   shop-web    OutOfSync  Missing
apps   Deployment  shop-dev   shop-redis  OutOfSync  Missing
apps   Deployment  shop-dev   shop-web    OutOfSync  Missing

===== /ConfigMap shop-dev/shop-web ======
0a1,18
> apiVersion: v1
…
```

Look at the Application's last lines too (`cat 02-app-dev.yaml`): **`ignoreDifferences` on the Redis Secret.** Argo CD renders the chart with `helm template`, where M18's `lookup` finds nothing, so every render has a *new* random password. Without these lines every sync would overwrite the Secret, Redis (started with the old password) would refuse the new web Pods, and they would never become ready: exactly what happened in testing. `RespectIgnoreDifferences=true` makes the sync leave that field alone. Helm features that need the live cluster (`lookup`, some hooks) behave differently under GitOps.

An **Application** says: this path in this repo, rendered this way, belongs in this cluster and namespace. Argo CD rendered the chart and found nothing in the cluster: OutOfSync and Missing. Nothing is applied until you sync.

```bash
argocd app sync shop-dev
argocd app wait shop-dev --health --timeout 180
argocd app get shop-dev -o tree 2>/dev/null || argocd app resources shop-dev
helm list -n shop-dev
```

**Expected** (shortened; about 20 seconds):

```
Message:            successfully synced (all tasks run)

GROUP  KIND        NAMESPACE  NAME          STATUS     HEALTH       HOOK     MESSAGE
       Namespace              shop-dev      Running    Synced                namespace/shop-dev created
batch  Job         shop-dev   shop-migrate  Succeeded  Synced       PreSync  Reached expected number of succeeded pods
       Secret      shop-dev   shop-redis    Synced                           secret/shop-redis created
…
apps   Deployment  shop-dev   shop-web      Synced     Progressing           deployment.apps/shop-web created
…
KIND/NAME                           STATUS  HEALTH   MESSAGE
Deployment/shop-web                 Synced  Healthy  deployment.apps/shop-web created
└─ReplicaSet/shop-web-798b4f4f59            Healthy
  └─Pod/shop-web-798b4f4f59-r2tgm           Healthy
…
NAME	NAMESPACE	REVISION	UPDATED	STATUS	CHART	APP VERSION
```

The `shop-migrate` Job ran first (`HOOK PreSync`), then the rest; `Synced` and `Healthy`. `helm list` is **empty**: Argo CD uses Helm only to render. The release is the Application, not a Helm release, so `helm upgrade` by hand would fight Argo CD.

**Why the Job ran first.** Argo CD maps Helm hooks to its own **sync phases**: `pre-install,pre-upgrade` becomes **PreSync**. Inside a phase, **sync waves** (`argocd.argoproj.io/sync-wave: "-1"`) order resources: the way to run a database migration before the app.

## Exercise 4: Automated sync, self-heal and prune

**4.1 Switch on automation.**

```bash
argocd app set shop-dev --sync-policy automated --self-heal --auto-prune
argocd app get shop-dev | grep -E '^Sync Policy|^Sync Status|^Health Status'
```

**Expected:**

```
Sync Policy:        Automated (Prune)
Sync Status:        Synced to main (f1a9053)
Health Status:      Healthy
```

**4.2 A hand edit.** Predict first: what happens to a `kubectl scale`?

```bash
kubectl -n shop-dev scale deploy/shop-web --replicas=4
timeout 20 kubectl -n shop-dev get deploy shop-web -w
```

**Expected** (some lines left out):

```
deployment.apps/shop-web scaled
NAME       READY   UP-TO-DATE   AVAILABLE   AGE
shop-web   1/4     1            1           43s
shop-web   1/4     4            1           43s
shop-web   1/1     4            1           43s
shop-web   1/1     1            1           43s
```

**Self-heal** saw the live Deployment differ from Git (4 vs 1) and put it back within seconds. In GitOps the cluster isn't the place to make changes: `kubectl edit` is undone.

**4.3 A change through Git.**

```bash
cd ~/lab/work/m19/shop-deploy
sed -i 's/^  title: .*/  title: "Shop (dev, from Git)"/' shop/values-dev.yaml
git commit -qam "dev: new title" && git push -q
cd ~/lab/work/m19
argocd app get shop-dev --refresh | grep -E '^Sync Status|^Health Status'
until [ "$(kubectl -n shop-dev get cm shop-web -o jsonpath='{.data.APP_TITLE}')" = "Shop (dev, from Git)" ]; do sleep 2; done
kubectl -n shop-dev rollout status deploy/shop-web
kubectl get --raw "/api/v1/namespaces/shop-dev/services/shop-web:80/proxy/api/info" | jq -c '{title, redis_ok: (.redis_error == null)}'
```

**Expected** (about 15 seconds):

```
Sync Status:        OutOfSync from main (df3bab3)
Health Status:      Healthy
deployment "shop-web" successfully rolled out
{"title":"Shop (dev, from Git)","redis_ok":true}
```

`--refresh` made Argo CD look at Git now instead of at the next poll (60 s here; a Git webhook makes it instant): it saw the new commit, then auto-sync applied it a few seconds later. The checksum annotation from M18 rolled the web Pod, and `redis_ok` is still true thanks to `ignoreDifferences`.

**4.4 Prune.** Add an object through Git, then remove it through Git:

```bash
cd ~/lab/work/m19/shop-deploy
cat > shop/templates/feature-flags.yaml <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ include "shop.fullname" . }}-flags
data:
  newCheckout: "false"
EOF
git add . && git commit -qm "add feature flags" && git push -q
cd ~/lab/work/m19 && argocd app get shop-dev --refresh >/dev/null
until kubectl -n shop-dev get cm shop-flags 2>/dev/null; do sleep 2; done
cd ~/lab/work/m19/shop-deploy
git rm -q shop/templates/feature-flags.yaml && git commit -qm "remove feature flags" && git push -q
cd ~/lab/work/m19 && argocd app get shop-dev --refresh >/dev/null
while kubectl -n shop-dev get cm shop-flags >/dev/null 2>&1; do sleep 2; done; echo "shop-flags pruned"
```

**Expected:**

```
NAME         DATA   AGE
shop-flags   1      2s
shop-flags   pruned
```

(The `until` and `while` loops wait for the auto-sync; a fixed `sleep 5` was too short in testing.)

With **prune**, an object removed from Git is removed from the cluster. Without it, Argo CD only marks the object as no longer in Git and leaves it running: safer for a first rollout, untidy over time.

## Exercise 5: Drift that isn't a mistake: replicas owned by an HPA

**5.1 An HPA fights the Git value.** Enable the chart's HPA, and keep `replicas` in the Deployment on purpose:

```bash
cd ~/lab/work/m19/shop-deploy
sed -i 's/{{- if not .Values.web.autoscaling.enabled }}/{{- if true }}/' shop/templates/web-deployment.yaml
cat >> shop/values-dev.yaml <<'EOF'
  autoscaling:
    enabled: true
    minReplicas: 3
    maxReplicas: 5
    targetCPU: 70
EOF
git commit -qam "dev: HPA with minReplicas 3, replicas still in the Deployment" && git push -q
cd ~/lab/work/m19
argocd app get shop-dev --refresh >/dev/null
sleep 30
for i in $(seq 12); do echo "$(date +%T) Deployment spec.replicas=$(kubectl -n shop-dev get deploy shop-web -o jsonpath='{.spec.replicas}')  HPA wants=$(kubectl -n shop-dev get hpa shop-web -o jsonpath='{.status.desiredReplicas}')"; sleep 5; done
kubectl -n argocd logs sts/argocd-application-controller --since=2m | grep -c 'Initiated automated sync'
```

**Expected** (watch for the 1):

```
17:11:35 Deployment spec.replicas=1  HPA wants=3
17:11:40 Deployment spec.replicas=3  HPA wants=3
…
17:12:16 Deployment spec.replicas=3  HPA wants=3
17:12:21 Deployment spec.replicas=1  HPA wants=3
17:12:26 Deployment spec.replicas=3  HPA wants=3
10
```

The HPA scales to 3 (its minimum); Git says 1; self-heal puts 1 back; the HPA scales to 3 again, every half-minute or so. `argocd app history` doesn't show it (the Git revision never changes), but the controller log counts the automated syncs. Two controllers own one field, and Pods churn.

**5.2 Tell Argo CD to ignore the field.**

```bash
kubectl -n argocd patch application shop-dev --type=merge -p '{
  "spec":{"ignoreDifferences":[{"kind":"Secret","name":"shop-redis","jsonPointers":["/data"]},
    {"group":"apps","kind":"Deployment","name":"shop-web","jsonPointers":["/spec/replicas"]}],
  "syncPolicy":{"syncOptions":["CreateNamespace=true","RespectIgnoreDifferences=true"]}}}'
sleep 30
for i in $(seq 10); do printf '%s ' "$(kubectl -n shop-dev get deploy shop-web -o jsonpath='{.spec.replicas}')"; sleep 5; done; echo
argocd app get shop-dev | grep -E '^Sync Status|^Health Status'
```

**Expected:**

```
application.argoproj.io/shop-dev patched
3 3 3 3 3 3 3 3 3 3
Sync Status:        Synced to main (ef8fe49)
Health Status:      Healthy
```

The patch keeps the Secret entry from Exercise 3: a merge patch replaces the whole list. `ignoreDifferences` hides the field from the comparison; `RespectIgnoreDifferences` also keeps the sync from writing it. The chart's own fix (from M18: omit `replicas` when autoscaling is on) is better still: put the template line back the way it was.

```bash
cd ~/lab/work/m19/shop-deploy && git checkout HEAD~1 -- shop/templates/web-deployment.yaml && git commit -qam "chart: no replicas when the HPA owns them" && git push -q && cd ~/lab/work/m19
```

## Exercise 6: Rollback

**6.1 A bad release through Git.**

```bash
cd ~/lab/work/m19/shop-deploy
sed -i 's/^appVersion: .*/appVersion: "9.9"/' shop/Chart.yaml
git commit -qam "release 9.9" && git push -q
cd ~/lab/work/m19
argocd app get shop-dev --refresh >/dev/null; sleep 40
argocd app get shop-dev | grep -E '^Sync Status|^Health Status'
kubectl -n shop-dev get pods -l app.kubernetes.io/component=web
```

**Expected:**

```
Sync Status:        Synced to main (b562657)
Health Status:      Progressing
NAME                        READY   STATUS             RESTARTS   AGE
shop-web-7bfbb6c896-vjr8r   0/1     ImagePullBackOff   0          28s
shop-web-b8f589664-kzs5r    1/1     Running            0          4m53s
shop-web-b8f589664-pm9jz    1/1     Running            0          2m30s
shop-web-b8f589664-wm7rb    1/1     Running            0          2m30s
```

Synced, because the cluster matches Git: Git is wrong. The new Pod can't pull `localhost/web:9.9`, while the old Pods keep serving because the rollout waits for readiness (M5). Health stays `Progressing` until the Deployment's progress deadline (10 minutes by default), then turns `Degraded`.

**6.2 The GitOps way: `git revert`.**

```bash
cd ~/lab/work/m19/shop-deploy
git revert --no-edit HEAD && git push -q
git log --oneline -3
cd ~/lab/work/m19
argocd app get shop-dev --refresh >/dev/null; argocd app wait shop-dev --health --timeout 120
```

**Expected:**

```
31bb2d5 Revert "release 9.9"
b562657 release 9.9
811bbdd chart: no replicas when the HPA owns them
Sync Status:        Synced to main (31bb2d5)
Health Status:      Healthy
```

Healthy again within about 10 seconds. Git still shows what happened and who undid it.

**6.3 The other way, and its catch.**

```bash
argocd app history shop-dev | tail -4
argocd app rollback shop-dev <ID-of-a-good-revision>
```

**Expected:**

```
2       2026-12-04 17:10:26 +0530 IST  main (575bd27)
3       2026-12-04 17:10:39 +0530 IST  main (ef8fe49)
4       2026-12-04 17:14:26 +0530 IST  main (b562657)
5       2026-12-04 17:15:03 +0530 IST  main (31bb2d5)
{"level":"fatal","msg":"rpc error: code = FailedPrecondition desc = rollback cannot be initiated when auto-sync is enabled","time":"…"}
```

`argocd app rollback` deploys an older revision that Git no longer points at, so Argo CD insists that auto-sync is off first, and **leaves it off**: the cluster and Git now disagree until someone fixes Git. Use it only as an emergency brake, then fix Git and turn auto-sync back on.

## Exercise 7: Access control with an AppProject

```bash
cat 03-project.yaml
kubectl apply -f 03-project.yaml
sleep 5
argocd app get shop-sneaky | grep -E '^Sync Status|^Health Status'
kubectl -n argocd get application shop-sneaky -o jsonpath='{.status.conditions[*].message}'; echo
```

**Expected:**

```
appproject.argoproj.io/team-a created
application.argoproj.io/shop-sneaky created
Sync Status:        Unknown
Health Status:      Unknown
application destination server 'https://kubernetes.default.svc' and namespace 'kube-system' do not match any of the allowed destinations in project 'team-a'
```

An **AppProject** limits which repositories, clusters, namespaces and resource kinds a team's Applications may use. `default` allows everything, so give each team its own project. Argo CD's own RBAC (`argocd-rbac-cm`) then says who may sync or edit which project, usually by Keycloak group: the instructor demo below shows it.

## Instructor demo: single sign-on with Keycloak (watch)

*The instructor runs this on the instructor VM after Exercise 7, about 10 minutes. You watch; the files are in `sso/` if you want to repeat it after the course.*

So far everyone logs in to Argo CD as `admin`. In a team, people log in with their company identity, and **groups** from the identity provider decide what each person may do. The demo uses Keycloak from M14, with a realm `shop` and two users: **alice** in group `shop-admins` and **carol** in group `shop-staff`.

**One issuer for both sides.** The browser and argocd-server must both reach Keycloak under the **same** URL, because the issuer in the token must match the one Argo CD was told (the lesson of M15 and M20 incident 7.2). The demo uses `http://keycloak.localhost:30091`:

- **Browser:** browsers resolve any `*.localhost` name to the loopback address, so `keycloak.localhost:30091` reaches the kind host port 30091 on the VM, or on your laptop through an SSH tunnel. No hosts file to edit.
- **argocd-server:** a `hostAlias` in the Pod maps the same name to the kind node's IP, where the NodePort 30091 listens.

**Step 1: Keycloak and the realm** (about 2 minutes)

```bash
lab images m14                       # Keycloak image into kind, if M14's images aren't loaded
kubectl create namespace identity
kubectl -n identity create secret generic kc-admin --from-literal=password="$(openssl rand -hex 10)"
helm install keycloak ~/lab/charts/keycloakx-*.tgz -n identity -f sso/keycloak-values.yaml --wait --timeout 6m
curl -s localhost:30091/realms/master/.well-known/openid-configuration | jq -r .issuer

KC="kubectl -n identity exec -i keycloak-keycloakx-0 -- /opt/keycloak/bin/kcadm.sh"
$KC config credentials --server http://localhost:8080 --realm master --user admin \
  --password "$(kubectl -n identity get secret kc-admin -o jsonpath='{.data.password}' | base64 -d)"
$KC create realms -s realm=shop -s enabled=true
$KC create groups -r shop -s name=shop-admins
$KC create groups -r shop -s name=shop-staff
for u in alice:Admin:shop-admins carol:Staff:shop-staff; do
  IFS=: read -r n last grp <<<"$u"
  $KC create users -r shop -s username=$n -s enabled=true -s email=$n@shop.lab -s emailVerified=true \
    -s firstName=${n^} -s lastName=$last
  $KC set-password -r shop --username $n --new-password Shop-$n-2026
  uid=$($KC get users -r shop -q username=$n --fields id --format csv --noquotes)
  gid=$($KC get groups -r shop -q search=$grp --fields id --format csv --noquotes)
  $KC update users/$uid/groups/$gid -r shop -s realm=shop -s userId=$uid -s groupId=$gid -n
done
CID=$($KC create clients -r shop -s clientId=argocd -s publicClient=false -s standardFlowEnabled=true \
  -s directAccessGrantsEnabled=true -s rootUrl=http://localhost:8080 \
  -s 'redirectUris=["http://localhost:8080/auth/callback"]' -i)
$KC create clients/$CID/protocol-mappers/models -r shop -s name=groups -s protocol=openid-connect \
  -s protocolMapper=oidc-group-membership-mapper -s 'config."claim.name"=groups' -s 'config."full.path"=false' \
  -s 'config."id.token.claim"=true' -s 'config."access.token.claim"=true' -s 'config."userinfo.token.claim"=true'
```

**Expected** (Keycloak took 77 s in testing; IDs differ):

```
STATUS: deployed
http://keycloak.localhost:30091/realms/master
Logging into http://localhost:8080 as user admin of realm master
Created new realm with id 'shop'
Created new group with id 'e395e6a3-f9cf-42dc-971a-d5a0bb25d914'
Created new group with id '7750eef5-adaa-4efa-a8a5-48c46e8e9eb9'
Created new user with id 'a96856ca-4c3c-44f4-85a6-f348a80dde64'
Created new user with id 'a14b35f9-6956-4476-a22a-3d74ad192025'
Created new model with id 'ee4949e6-bb48-4abc-bc0a-fd8432f03386'
```

`argocd` is a **confidential** client: Argo CD proves who it is with a client secret when it exchanges the login code for tokens. The **group mapper** puts the user's groups into the tokens as a `groups` claim, without the leading `/`. Direct access grants are on only so the CLI check in step 3 can get a token without a browser; leave them off in production.

**Step 2: Argo CD trusts the realm**

```bash
cat sso/argocd-sso-values.yaml
kubectl -n argocd create secret generic argocd-oidc \
  --from-literal=clientSecret="$($KC get clients/$CID/client-secret -r shop --fields value --format csv --noquotes)"
kubectl -n argocd label secret argocd-oidc app.kubernetes.io/part-of=argocd
NODEIP=$(kubectl get node lab-control-plane -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
helm upgrade argocd ~/lab/charts/argo-cd-*.tgz -n argocd -f argocd-values.yaml -f sso/argocd-sso-values.yaml \
  --set "global.hostAliases[0].ip=$NODEIP" --set "global.hostAliases[0].hostnames[0]=keycloak.localhost" --wait
kubectl -n argocd exec deploy/argocd-server -- grep keycloak /etc/hosts
kubectl -n argocd logs deploy/argocd-server | grep 'serving on'
```

**Expected** (about 25 seconds):

```
secret/argocd-oidc created
secret/argocd-oidc labeled
Release "argocd" has been upgraded. Happy Helming!
10.89.0.4	keycloak.localhost
… msg="argocd v3.6.4 serving on port 8080 (url: http://localhost:8080, tls: false, namespace: argocd, sso: true)"
```

`oidc.config` names the issuer, the client, and the secret as `$argocd-oidc:clientSecret` (Argo CD reads other Secrets only if they carry the label `app.kubernetes.io/part-of: argocd`). `argocd-rbac-cm` maps groups to roles: `shop-admins` → `role:admin`, `shop-staff` → `role:readonly`, and `policy.default: ""` gives nobody else anything. The chart only has `global.hostAliases` (there's no per-component setting), so every Argo CD Pod gets the line; only argocd-server uses it.

**Step 3: who may do what**

In a browser: on the instructor VM, open `http://localhost:8080` (`kubectl -n argocd port-forward svc/argocd-server 8080:80 &`). From a laptop, tunnel both ports first: `ssh -L 8080:localhost:8080 -L 30091:localhost:30091 student@<VM>`. Click **LOG IN VIA KEYCLOAK**, sign in as `carol` / `Shop-carol-2026`, open shop-dev and press **SYNC**: Argo CD refuses. Log out, sign in as `alice` / `Shop-alice-2026`, and the sync runs.

The same check from the command line, with each user's ID token:

```bash
CS=$(kubectl -n argocd get secret argocd-oidc -o jsonpath='{.data.clientSecret}' | base64 -d)
tok() { curl -s localhost:30091/realms/shop/protocol/openid-connect/token -d grant_type=password \
  -d client_id=argocd -d client_secret="$CS" -d username=$1 -d password=Shop-$1-2026 -d scope=openid | jq -r .id_token; }
A=$(tok alice); C=$(tok carol)
argocd account get-user-info --auth-token $C
argocd account can-i sync applications default/shop-dev --auth-token $C
argocd app sync shop-dev --auth-token $C
argocd account can-i sync applications default/shop-dev --auth-token $A
argocd app sync shop-dev --auth-token $A | grep -E '^Phase|^Message'
```

**Expected:**

```
Logged In: true
Username: carol@shop.lab
Issuer: http://keycloak.localhost:30091/realms/shop
Groups: shop-staff
no
{"level":"fatal","msg":"rpc error: code = PermissionDenied desc = permission denied: applications, sync, default/shop-dev, sub: a14b35f9-6956-4476-a22a-3d74ad192025, iat: 2026-12-05T03:14:56Z", …}
yes
Phase:              Succeeded
Message:            successfully synced (all tasks run)
```

Carol can see everything (`role:readonly`) and change nothing; alice is admin. Nobody shares the `admin` password any more. Leaving the company means being removed from Keycloak, and Argo CD needs no change. In production: Argo CD behind HTTPS with a real hostname, Keycloak (or the company IdP) under its own hostname, the local `admin` account disabled (`admin.enabled: "false"`), and a policy line per team project, for example `p, role:team-a, applications, sync, team-a/*, allow`.

**Clean-up of the demo** (about 30 seconds; Argo CD and shop-dev stay):

```bash
helm upgrade argocd ~/lab/charts/argo-cd-*.tgz -n argocd -f argocd-values.yaml --wait
kubectl -n argocd delete secret argocd-oidc
helm uninstall keycloak -n identity --wait
kubectl delete namespace identity
```

## Break-fix challenge

```bash
kubectl -n argocd patch application shop-dev --type=merge -p '{"spec":{"source":{"path":"shpo"}}}'
```

**Symptom:** the app shows `Unknown` sync status, and new commits no longer arrive. Find out why, and fix it.

<details><summary>Hint</summary>

`argocd app get shop-dev` lists **Conditions**. What does Argo CD say about the source?

</details>

<details><summary>Answer</summary>

```
Sync Status:        Unknown
Health Status:      Healthy
CONDITION        MESSAGE
ComparisonError  Failed to load target state: failed to generate manifest for source 1 of 1: rpc error: code = Unknown desc = shpo: app path does not exist
```

The path `shpo` isn't in the repository, so the repo-server can't render anything. The live objects stay as they were (Argo CD never deletes because of a comparison error), which is why the app kept working and the fault was easy to miss. Fix:

```bash
kubectl -n argocd patch application shop-dev --type=merge -p '{"spec":{"source":{"path":"shop"}}}'
```

In real life the Application itself lives in Git too (app-of-apps), so this typo would arrive by pull request, and a reviewer could catch it.

</details>

## Clean-up

```bash
kubectl -n argocd delete application shop-sneaky
argocd app delete shop-dev --cascade --yes --wait
kill %1 %2 2>/dev/null; pkill -f '[p]ort-forward svc/(gitea|argocd-server)' || true
helm uninstall argocd -n argocd --wait
kubectl delete namespace argocd git shop-dev
kubectl get crd -o name | grep argoproj.io | xargs -r kubectl delete
argocd logout port-forward; unset GITPW ARGOCD_OPTS
```

**Expected** (about 20 seconds; shortened):

```
application.argoproj.io "shop-sneaky" deleted from argocd namespace
application 'shop-dev' deleted
These resources were kept due to the resource policy:
[CustomResourceDefinition] applications.argoproj.io
…
release "argocd" uninstalled
namespace "argocd" deleted
namespace "git" deleted
namespace "shop-dev" deleted
customresourcedefinition.apiextensions.k8s.io "applications.argoproj.io" deleted
…
Logged out from 'port-forward'
```

`--cascade` deleted the shop's objects with the Application, and `--wait` waited for that: Argo CD must still be running to finish it. (Without `--wait`, `helm uninstall` removed the controller first, the Application kept its `resources-finalizer.argocd.argoproj.io`, and namespace `argocd` hung in `Terminating`.) then Argo CD, Gitea and their CRDs went (Helm keeps CRDs, hence the last delete). Keep `~/lab/work/m19/shop-deploy/`: M20 starts from it.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Argo CD login page has no **LOG IN VIA KEYCLOAK** button, or the login ends in `invalid_issuer` / `failed to verify` | `oidc.config` not loaded, or the issuer differs between browser and argocd-server | `kubectl -n argocd logs deploy/argocd-server \| grep 'sso: true'`; `grep keycloak /etc/hosts` in the argocd-server Pod; the token's `iss` must be `http://keycloak.localhost:30091/realms/shop` |
| `git push` asks again and again | credential cache expired, or another shell | `git config credential.helper 'cache --timeout=10800'`, push again |
| `argocd …`: `Argo CD server address unspecified` | `ARGOCD_OPTS` isn't set in this shell | `export ARGOCD_OPTS="--port-forward --port-forward-namespace argocd --plaintext"` |
| `argocd login localhost:8080`: `dial tcp [::1]:8080: connection refused`, kubectl says `lost connection to pod` | the CLI over a `kubectl port-forward` | use `ARGOCD_OPTS` (Exercise 2); keep the kubectl port-forward for the browser |
| `git commit`: `empty ident name … not allowed` | no Git author set | `git config --global user.name student; git config --global user.email student@shop.lab` |
| New web Pods never Ready after a sync, `/readyz` 503 | the Redis Secret was re-rendered with a new password | `ignoreDifferences` on Secret `/data` + `RespectIgnoreDifferences=true` (02-app-dev.yaml) |
| App stays OutOfSync after a commit | Argo CD hasn't polled yet | `argocd app get shop-dev --refresh` |
| `ComparisonError` | wrong path, branch or values file name | read the condition message; fix the Application |
| Replicas flap | HPA and Git both own `spec.replicas` | Exercise 5 |
| `rollback cannot be initiated when auto-sync is enabled` | by design | prefer `git revert`; or `argocd app set shop-dev --sync-policy none` first |
| Namespace `argocd` stuck in `Terminating` | an Application still has its finalizer and the controller is gone | `kubectl -n argocd patch application shop-dev --type=json -p '[{"op":"remove","path":"/metadata/finalizers"}]'` |
| `helm list` shows nothing | expected: Argo CD renders with Helm but doesn't create Helm releases | look at the Application instead |
