# M19 · GitOps with Argo CD: Git is the only way in

> **DRAFT by the publisher (claude.ai), 4 Dec 2026. Not yet tested on a lab VM.** Every **Expected** block marked *(draft)* shows the expected shape; the engine replaces it with real output. It uses only what is in the 4 Dec golden image: the argo-cd chart and its images, `docker.io/gitea/gitea:28.4.0-rootless`, the `argocd` and `helm` CLIs, and the shop chart from M18. Topic 5.6's Keycloak SSO is an instructor demo (see notes.md).

Outline topics 5.3 to 5.7. You run a Git server in the cluster, put the M18 shop chart in it, and let Argo CD deliver it. Then you see the GitOps rules at work: changes go in through Git, hand edits are reverted, drift is visible, rollback is a `git revert`, and an AppProject limits what a team can deploy where.

**Time:** about 2 hours 30 minutes.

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

**Expected** *(draft)*:

```
deployment "gitea" successfully rolled out
New user 'student' has been successfully created!
http://gitea.git.svc:3000/student/shop-deploy.git
```

The repository is public inside the cluster, so Argo CD needs no credentials to read it; a real repo would be private, with a read-only deploy key or token stored as an Argo CD repository Secret. The clone URL is the in-cluster name: that's the address Argo CD uses. You reach it through the port-forward on `localhost:3000`.

**1.2 Push the chart.**

```bash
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

**Expected** *(draft)*: Git asks for the username and password once (paste them from the echo line; the credential cache keeps them for 3 hours), then `branch 'main' set up to track 'origin/main'`. Nothing secret is written into the repository or into `.git/config`.

## Exercise 2: Install Argo CD and log in

```bash
cat argocd-values.yaml
helm install argocd ~/lab/charts/argo-cd-*.tgz -n argocd --create-namespace -f argocd-values.yaml --wait
kubectl -n argocd get pods
kubectl -n argocd port-forward svc/argocd-server 8080:80 >/dev/null &
sleep 2
argocd login localhost:8080 --plaintext --username admin \
  --password "$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"
argocd version --short
```

**Expected** *(draft)*:

```
NAME                                                READY   STATUS    RESTARTS   AGE
argocd-application-controller-0                     1/1     Running   0          60s
argocd-applicationset-controller-6c…                1/1     Running   0          60s
argocd-redis-7d…                                    1/1     Running   0          60s
argocd-repo-server-5b…                              1/1     Running   0          60s
argocd-server-74…                                   1/1     Running   0          60s
'admin:login' logged in successfully
argocd: v3.6.4+…
argocd-server: v3.6.4+…
```

Four parts matter. The **API server** serves the UI, the CLI and webhooks. The **repo-server** clones Git and renders manifests (plain YAML, Kustomize or Helm: it runs `helm template`). The **application-controller** compares the rendered manifests with the cluster and syncs. **Redis** caches. The web UI is at `http://localhost:8080` in the VM's Firefox (user `admin`, the same password).

## Exercise 3: The first Application, synced by hand

```bash
cat 02-app-dev.yaml
kubectl apply -f 02-app-dev.yaml
sleep 10
argocd app get shop-dev
argocd app diff shop-dev | head -20
```

**Expected** *(draft)*:

```
Name:               argocd/shop-dev
Project:            default
Server:             https://kubernetes.default.svc
Namespace:          shop-dev
Repo:               http://gitea.git.svc:3000/student/shop-deploy.git
Target:             main
Path:               shop
Helm Values:        values-dev.yaml
Sync Policy:        Manual
Sync Status:        OutOfSync from main (a1b2c3d)
Health Status:      Missing

KIND        NAMESPACE  NAME         STATUS     HEALTH   HOOK  MESSAGE
Secret      shop-dev   shop-redis   OutOfSync  Missing
ConfigMap   shop-dev   shop-web     OutOfSync  Missing
...
```

An **Application** says: this path in this repo, rendered this way, belongs in this cluster and namespace. Argo CD rendered the chart and found nothing in the cluster: OutOfSync and Missing. Nothing is applied until you sync.

```bash
argocd app sync shop-dev
argocd app wait shop-dev --health --timeout 180
argocd app get shop-dev -o tree 2>/dev/null || argocd app resources shop-dev
helm list -n shop-dev
```

**Expected** *(draft)*: the sync runs the `shop-migrate` Job first (shown with `HOOK PreSync`), then the rest; `Synced` and `Healthy`. `helm list` is **empty**: Argo CD uses Helm only to render. The release is the Application, not a Helm release, so `helm upgrade` by hand would fight Argo CD.

**Why the Job ran first.** Argo CD maps Helm hooks to its own **sync phases**: `pre-install,pre-upgrade` becomes **PreSync**. Inside a phase, **sync waves** (`argocd.argoproj.io/sync-wave: "-1"`) order resources: the way to run a database migration before the app.

## Exercise 4: Automated sync, self-heal and prune

**4.1 Switch on automation.**

```bash
argocd app set shop-dev --sync-policy automated --self-heal --auto-prune
argocd app get shop-dev | grep -E 'Sync Policy|Sync Status|Health'
```

**4.2 A hand edit.** Predict first: what happens to a `kubectl scale`?

```bash
kubectl -n shop-dev scale deploy/shop-web --replicas=4
kubectl -n shop-dev get deploy shop-web -w &
sleep 20; kill %1
argocd app history shop-dev | tail -3
```

**Expected** *(draft)*:

```
NAME       READY   UP-TO-DATE   AVAILABLE   AGE
shop-web   1/4     4            1           5m
shop-web   1/1     1            1           5m
```

**Self-heal** saw the live Deployment differ from Git (4 vs 1) and put it back within seconds. In GitOps the cluster isn't the place to make changes: `kubectl edit` is undone.

**4.3 A change through Git.**

```bash
cd ~/lab/work/m19/shop-deploy
sed -i 's/^  title: .*/  title: "Shop (dev, from Git)"/' shop/values-dev.yaml
git commit -qam "dev: new title" && git push -q
cd ~/lab/work/m19
argocd app get shop-dev --refresh | grep -E 'Sync Status|Health'
kubectl -n shop-dev get cm shop-web -o jsonpath='{.data.APP_TITLE}'; echo
```

**Expected** *(draft)*: `Synced to main (<new sha>)`, `Healthy`, and `Shop (dev, from Git)`. `--refresh` asks Argo CD to look now instead of waiting for the next poll (60 s here; a Git webhook makes it instant). The checksum annotation from M18 rolled the web Pod.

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
cd ~/lab/work/m19 && argocd app get shop-dev --refresh >/dev/null; sleep 5
kubectl -n shop-dev get cm shop-flags
cd ~/lab/work/m19/shop-deploy
git rm -q shop/templates/feature-flags.yaml && git commit -qm "remove feature flags" && git push -q
cd ~/lab/work/m19 && argocd app get shop-dev --refresh >/dev/null; sleep 5
kubectl -n shop-dev get cm shop-flags
```

**Expected** *(draft)*:

```
NAME         DATA   AGE
shop-flags   1      4s
Error from server (NotFound): configmaps "shop-flags" not found
```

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
sleep 60
kubectl -n shop-dev get hpa,deploy shop-web
argocd app history shop-dev | tail -4
```

**Expected** *(draft)*: the HPA scales to 3 (its minimum); Git says 1; self-heal puts 1 back; the HPA scales to 3 again. The history shows repeated auto-syncs and the Pods churn. Two controllers own one field.

**5.2 Tell Argo CD to ignore the field.**

```bash
kubectl -n argocd patch application shop-dev --type=merge -p '{
  "spec":{"ignoreDifferences":[{"kind":"Secret","name":"shop-redis","jsonPointers":["/data"]},
    {"group":"apps","kind":"Deployment","name":"shop-web","jsonPointers":["/spec/replicas"]}],
  "syncPolicy":{"syncOptions":["CreateNamespace=true","RespectIgnoreDifferences=true"]}}}'
sleep 30
kubectl -n shop-dev get deploy shop-web
argocd app get shop-dev | grep -E 'Sync Status|Health'
```

**Expected** *(draft)*: 3 replicas, stable; `Synced`, `Healthy`. `ignoreDifferences` hides the field from the comparison; `RespectIgnoreDifferences` also keeps the sync from writing it. The chart's own fix (from M18: omit `replicas` when autoscaling is on) is better still: put the template line back the way it was.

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
argocd app get shop-dev | grep -E 'Sync Status|Health'
kubectl -n shop-dev get pods -l app.kubernetes.io/component=web
```

**Expected** *(draft)*: `Synced`, `Degraded`; a new web Pod in `ErrImagePull` (there's no `localhost/web:9.9`), while the old Pod keeps serving because the rollout waits for readiness (M5).

**6.2 The GitOps way: `git revert`.**

```bash
cd ~/lab/work/m19/shop-deploy
git revert --no-edit HEAD && git push -q
git log --oneline -3
cd ~/lab/work/m19
argocd app get shop-dev --refresh >/dev/null; argocd app wait shop-dev --health --timeout 120
```

**Expected** *(draft)*: `Revert "release 9.9"` on top of the history; the app is Healthy again. Git still shows what happened and who undid it.

**6.3 The other way, and its catch.**

```bash
argocd app history shop-dev | tail -4
argocd app rollback shop-dev <ID-of-a-good-revision>
```

**Expected** *(draft)*:

```
FATA[0000] rpc error: code = FailedPrecondition desc = rollback cannot be initiated when auto-sync is enabled
```

`argocd app rollback` deploys an older revision that Git no longer points at, so Argo CD insists that auto-sync is off first, and **leaves it off**: the cluster and Git now disagree until someone fixes Git. Use it only as an emergency brake, then fix Git and turn auto-sync back on.

## Exercise 7: Access control with an AppProject

```bash
cat 03-project.yaml
kubectl apply -f 03-project.yaml
sleep 5
argocd app get shop-sneaky | grep -E 'Sync Status|Conditions' -A2
kubectl -n argocd get application shop-sneaky -o jsonpath='{.status.conditions[*].message}'; echo
```

**Expected** *(draft)*:

```
application destination server 'https://kubernetes.default.svc' and namespace 'kube-system' do not match any of the allowed destinations in project 'team-a'
```

An **AppProject** limits which repositories, clusters, namespaces and resource kinds a team's Applications may use. `default` allows everything, so give each team its own project. Argo CD's own RBAC (`argocd-rbac-cm`) then says who may sync or edit which project, usually by Keycloak group (instructor demo).

## Break-fix challenge

```bash
kubectl -n argocd patch application shop-dev --type=merge -p '{"spec":{"source":{"path":"shpo"}}}'
```

**Symptom:** the app shows `Unknown` sync status, and new commits no longer arrive. Find out why, and fix it.

<details><summary>Hint</summary>

`argocd app get shop-dev` lists **Conditions**. What does Argo CD say about the source?

</details>

<details><summary>Answer</summary>

*(draft)*

```
CONDITION        MESSAGE
ComparisonError  Failed to load target state: … app path does not exist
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
argocd app delete shop-dev --cascade --yes
kill %1 %2 2>/dev/null; pkill -f 'port-forward svc/(gitea|argocd-server)' || true
helm uninstall argocd -n argocd --wait
kubectl delete namespace argocd git shop-dev
kubectl get crd -o name | grep argoproj.io | xargs -r kubectl delete
argocd logout localhost:8080; unset GITPW
```

**Expected** *(draft)*: `--cascade` deletes the shop's objects with the Application; then Argo CD, Gitea and their CRDs go. Keep `~/lab/work/m19/shop-deploy/`: M20 starts from it.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `git push` asks again and again | credential cache expired, or another shell | `git config credential.helper 'cache --timeout=10800'`, push again |
| `argocd login`: connection refused | the port-forward died | start it again: `kubectl -n argocd port-forward svc/argocd-server 8080:80 &` |
| App stays OutOfSync after a commit | Argo CD hasn't polled yet | `argocd app get shop-dev --refresh` |
| `ComparisonError` | wrong path, branch or values file name | read the condition message; fix the Application |
| Replicas flap | HPA and Git both own `spec.replicas` | Exercise 5 |
| `rollback cannot be initiated when auto-sync is enabled` | by design | prefer `git revert`; or `argocd app set shop-dev --sync-policy none` first |
| `helm list` shows nothing | expected: Argo CD renders with Helm but doesn't create Helm releases | look at the Application instead |
