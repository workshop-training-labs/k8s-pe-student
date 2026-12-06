# M18 · Helm chart authoring: package the shop once, deploy it everywhere

Outline topic 5.2. In M7 you *installed* other people's charts. Now you write one: the Day 1 two-tier shop (web + Redis) becomes a chart with templates, helpers, environment values, a schema, a hook and a test. You install it twice on kind (dev and prod), roll it back, then push it to OCIR as an OCI artifact and install it from there on OKE.

**Time:** about 1 hour 45 minutes.

Key terms: [GLOSSARY.md#m18](../GLOSSARY.md#m18)

**You need:** the baseline (kind cluster `lab` with `localhost/web:1.0`; on OKE your namespace `student$NN`, the OCIR repo `student$NN/web` with `web:1.0` and the Secret `ocir-pull` from M2). Behind? `lab start m18`.

## Before you start

**Starting state:** kind cluster `lab`, context `kind-lab`; OKE context `oke` from M2.

```bash
lab status
helm version --short
mkdir -p ~/lab/work/m18 && cd ~/lab/work/m18
```

**What a chart is.** A directory with a `Chart.yaml` (name and versions), a `values.yaml` (the knobs, with defaults) and `templates/` (Kubernetes YAML with Go-template placeholders). `helm install` renders the templates with the values and applies the result as one **release**, with a revision number you can upgrade and roll back. The same chart serves dev, prod and OKE: only the values change.

## Exercise 1: What `helm create` gives you

```bash
helm create demo
find demo -type f | sort
helm template demo ./demo | grep -E '^kind:|^# Source'
sed -n '1,25p' demo/templates/_helpers.tpl
```

**Expected** (Helm 4.3; the helpers are shortened):

```
Creating demo
demo/Chart.yaml
demo/.helmignore
demo/templates/deployment.yaml
demo/templates/_helpers.tpl
demo/templates/hpa.yaml
demo/templates/httproute.yaml
demo/templates/ingress.yaml
demo/templates/NOTES.txt
demo/templates/serviceaccount.yaml
demo/templates/service.yaml
demo/templates/tests/test-connection.yaml
demo/values.yaml
# Source: demo/templates/serviceaccount.yaml
kind: ServiceAccount
# Source: demo/templates/service.yaml
kind: Service
# Source: demo/templates/deployment.yaml
kind: Deployment
# Source: demo/templates/tests/test-connection.yaml
kind: Pod
{{/*
Expand the name of the chart.
*/}}
{{- define "demo.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}
…
```

Helm 4 scaffolds both an Ingress and a Gateway API HTTPRoute (M9); both are off by default, so neither renders.

`helm template` renders locally: nothing is sent to the cluster. `# Source:` tells you which template produced each object. `_helpers.tpl` holds **named templates** (`define`) that other templates `include`: the name and label logic lives once. Files starting with `_` render nothing on their own. The scaffold is a good reference but too generic for our app, so we write our own.

```bash
rm -rf demo
```

## Exercise 2: Write the shop chart

**2.1 Chart.yaml and values.yaml.**

```bash
mkdir -p shop/templates/tests
cat > shop/Chart.yaml <<'EOF'
apiVersion: v2
name: shop
description: The course's two-tier shop (web + Redis), packaged in M18
type: application
version: 0.1.0          # the chart's own version: bump it for every change to the chart
appVersion: "1.0"       # the app's version: the default image tag
EOF
cp ~/lab/course/m18/solution/shop/values.yaml shop/
cat shop/values.yaml
```

Two versions, two meanings. **version** is the chart's: you bump it whenever any file in the chart changes, and repositories key on it. **appVersion** is the software's: here it's the default image tag. A chart 0.4.2 can ship app 1.0.

**2.2 Helpers.** Type this one: it's the heart of every chart.

```bash
cat > shop/templates/_helpers.tpl <<'EOF'
{{/* The base name for every object: the release name, unless it already contains the chart name. */}}
{{- define "shop.fullname" -}}
{{- if contains .Chart.Name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name .Chart.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{/* Labels on every object (the recommended app.kubernetes.io set from M5). */}}
{{- define "shop.labels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Values.web.image.tag | default .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{/* Selector labels: must never change after the first install (selectors are immutable). */}}
{{- define "shop.selector" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}
EOF
```

Three things to notice. `{{-` and `-}}` trim whitespace, so the output has no stray blank lines. **Built-in objects** (`.Release`, `.Chart`, `.Values`, `.Capabilities`, `.Template`) carry everything Helm knows. The **selector** labels exclude the version on purpose: a Deployment's selector can't change after creation, so a label that changes with every release would break the next upgrade.

**2.3 The ConfigMap.** Type it too:

```bash
cat > shop/templates/configmap.yaml <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ include "shop.fullname" . }}-web
  labels:
    {{- include "shop.labels" . | nindent 4 }}
data:
  APP_TITLE: {{ .Values.web.title | quote }}
  APP_COLOR: {{ .Values.web.color | quote }}
  greeting.txt: |
    {{- .Values.web.greeting | nindent 4 }}
EOF
```

`include … | nindent 4` inserts a named template, adds a newline and indents every line by 4: the standard way to place a block inside YAML. `quote` makes `"#2b6cb0"` a string, so YAML doesn't read `#` as a comment.

**2.4 The other templates.** Copy them, then read the interesting lines:

```bash
cp ~/lab/course/m18/solution/shop/templates/{secret,web-deployment,web-service,redis,hpa,migrate-job}.yaml shop/templates/
cp ~/lab/course/m18/solution/shop/templates/NOTES.txt shop/templates/
cp ~/lab/course/m18/solution/shop/templates/tests/test-api.yaml shop/templates/tests/
grep -n 'if \|with \|default\|lookup\|checksum\|toYaml' shop/templates/*.yaml
```

**Expected** (excerpt):

```
shop/templates/hpa.yaml:1:{{- if .Values.web.autoscaling.enabled }}
shop/templates/redis.yaml:1:{{- if .Values.redis.enabled }}
shop/templates/secret.yaml:5:{{- $existing := lookup "v1" "Secret" .Release.Namespace $name }}
shop/templates/web-deployment.yaml:9:  {{- if not .Values.web.autoscaling.enabled }}
shop/templates/web-deployment.yaml:23:        checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") . | sha256sum }}
shop/templates/web-deployment.yaml:25:      {{- with .Values.imagePullSecrets }}
shop/templates/web-deployment.yaml:31:        image: "{{ .Values.web.image.repository }}:{{ .Values.web.image.tag | default .Chart.AppVersion }}"
```

**Flow control** in four forms: `if` (Redis and the HPA are optional), `with` (render a block only when the value is set, and make it `.` inside), `default` (the image tag falls back to appVersion) and `lookup` (read a live object: the Redis password survives upgrades instead of changing every time). The `checksum/config` annotation changes whenever the ConfigMap does, which rolls the Pods: M2 showed that env vars are read only at start.

**2.5 Render, lint, dry run.**

```bash
helm lint ./shop
helm template shop ./shop | grep -E '^kind:|replicas:|image:'
kubectl create namespace shop-dev
helm install shop ./shop -n shop-dev --dry-run=server | head -20
```

**Expected** (shortened at the end):

```
==> Linting ./shop
[INFO] Chart.yaml: icon is recommended

1 chart(s) linted, 0 chart(s) failed
kind: Secret
kind: ConfigMap
kind: Service
kind: Service
kind: Deployment
  replicas: 1
        image: docker.io/library/redis:7
kind: Deployment
  replicas: 2
        image: "localhost/web:1.0"
kind: Pod
    image: docker.io/curlimages/curl:latest
kind: Job
        image: docker.io/library/busybox:latest
namespace/shop-dev created
NAME: shop
LAST DEPLOYED: Fri Dec  4 16:55:12 2026
NAMESPACE: shop-dev
STATUS: pending-install
REVISION: 1
DESCRIPTION: Dry run complete
HOOKS:
---
# Source: shop/templates/tests/test-api.yaml
…
```

Three levels of checking: `lint` finds chart mistakes, `template` shows the YAML (offline, so `lookup` returns nothing), and `--dry-run=server` also asks the API server to validate every object without storing it. Use the last one before any real install.

## Exercise 3: Values for each environment

**3.1 Two value files.**

```bash
cp ~/lab/course/m18/solution/shop/values-{dev,prod}.yaml shop/
cat shop/values-dev.yaml shop/values-prod.yaml
```

**3.2 Precedence.** Predict first: values.yaml says 2 replicas, values-prod.yaml says 3, and you add `--set web.replicas=4`. Which wins?

```bash
helm template shop ./shop | grep 'replicas:' | tail -1
helm template shop ./shop -f shop/values-prod.yaml | grep 'replicas:' | tail -1
helm template shop ./shop -f shop/values-prod.yaml --set web.replicas=4 | grep 'replicas:' | tail -1
```

**Expected:**

```
  replicas: 2
  replicas: 3
  replicas: 4
```

The chart's `values.yaml` < each `-f` file in order < `--set`. Files win over defaults; the command line wins over files. Keep `--set` for one-offs: a value only on someone's command line isn't in Git.

**3.3 A typo.** Predict: what does Helm do with a misspelled key?

```bash
helm template shop ./shop --set web.replica=5 | grep 'replicas:' | tail -1
cp ~/lab/course/m18/solution/shop/values.schema.json shop/
helm template shop ./shop --set web.replica=5 | tail -2
```

**Expected:**

```
  replicas: 2
Error: values don't meet the specifications of the schema(s) in the following chart(s):
shop:
- at '/web': additional properties 'replica' not allowed
```

Without a schema, an unknown key is silently ignored: 2 replicas, no warning. `values.schema.json` (JSON Schema, with `additionalProperties: false`) turns the typo into an error at lint, template and install time.

**3.4 Install dev and prod.**

```bash
helm install shop ./shop -n shop-dev -f shop/values-dev.yaml
helm install shop ./shop -n shop-prod --create-namespace -f shop/values-prod.yaml
helm list -A | grep shop
kubectl -n shop-dev rollout status deploy/shop-web && kubectl -n shop-prod rollout status deploy/shop-web
for ns in shop-dev shop-prod; do
  kubectl get --raw "/api/v1/namespaces/$ns/services/shop-web:80/proxy/api/info" | jq -c '{title, namespace, redis_ok: (.redis_error == null)}'
done
```

**Expected** (after each install's NOTES; shortened):

```
shop    shop-dev    1   2026-12-04 16:55:12.822372736 +0530 IST   deployed   shop-0.1.0   1.0
shop    shop-prod   1   2026-12-04 16:55:20.856167489 +0530 IST   deployed   shop-0.1.0   1.0
deployment "shop-web" successfully rolled out
Waiting for deployment "shop-web" rollout to finish: 0 of 3 updated replicas are available...
…
deployment "shop-web" successfully rolled out
{"title":"Shop (dev)","namespace":"shop-dev","redis_ok":true}
{"title":"Shop (prod)","namespace":"shop-prod","redis_ok":true}
```

`kubectl get --raw …/services/shop-web:80/proxy/…` asks the API server to forward one request to the Service: no curl Pod needed. (In testing, `kubectl run curl --rm -i` finished before kubectl could attach, and its warning text broke `jq`.)

One chart, two releases, both named `shop`, in different namespaces. Each got its own random Redis password.

## Exercise 4: Upgrades, hooks, tests and rollback

**4.1 Upgrade with a new title, and watch the hook.**

```bash
P1=$(kubectl -n shop-dev get secret shop-redis -o jsonpath='{.data.REDIS_PASSWORD}')
kubectl -n shop-dev get jobs -w &
helm upgrade shop ./shop -n shop-dev -f shop/values-dev.yaml --set web.title="Shop (dev v2)"
kill %1
kubectl -n shop-dev rollout status deploy/shop-web
P2=$(kubectl -n shop-dev get secret shop-redis -o jsonpath='{.data.REDIS_PASSWORD}')
[ "$P1" = "$P2" ] && echo "password kept" || echo "password CHANGED"
kubectl -n shop-dev get pods -l app.kubernetes.io/component=web
```

**Expected** (the NOTES are left out):

```
NAME           STATUS    COMPLETIONS   DURATION   AGE
shop-migrate   Running   0/1                      0s
shop-migrate   Running   0/1           6s         6s
shop-migrate   SuccessCriteriaMet   0/1           7s         7s
shop-migrate   Complete             1/1           7s         7s
Release "shop" has been upgraded. Happy Helming!
deployment "shop-web" successfully rolled out
password kept
NAME                        READY   STATUS    RESTARTS   AGE
shop-web-546bcf7f8d-kt7pb   1/1     Running   0          10s
```

No comma in the title: `--set` splits on commas (`Shop (dev, v2)` fails with `key " v2)" has no value`). For a value with commas, escape them (`\,`) or put it in a values file.

The **hook** (`helm.sh/hook: pre-install,pre-upgrade`) ran the migrate Job *before* the new manifests were applied, and Helm waited for it; `hook-succeeded` then deleted it. The Pod is new because the checksum annotation changed. `lookup` kept the Redis password: without it, every upgrade would generate a new one, and the web Pods and Redis would disagree.

**4.2 Test, history, rollback.**

```bash
helm test shop -n shop-dev
helm history shop -n shop-dev
helm rollback shop 1 -n shop-dev
helm history shop -n shop-dev
kubectl -n shop-dev get cm shop-web -o jsonpath='{.data.APP_TITLE}'; echo
```

**Expected** (shortened):

```
TEST SUITE:     shop-test-api
Last Started:   Fri Dec  4 16:56:20 2026
Last Completed: Fri Dec  4 16:56:23 2026
Phase:          Succeeded
REVISION  UPDATED                   STATUS      CHART       APP VERSION  DESCRIPTION
1         Fri Dec  4 16:55:12 2026  superseded  shop-0.1.0  1.0          Install complete
2         Fri Dec  4 16:56:11 2026  deployed    shop-0.1.0  1.0          Upgrade complete
Rollback was a success! Happy Helming!
REVISION  UPDATED                   STATUS      CHART       APP VERSION  DESCRIPTION
1         Fri Dec  4 16:55:12 2026  superseded  shop-0.1.0  1.0          Install complete
2         Fri Dec  4 16:56:11 2026  superseded  shop-0.1.0  1.0          Upgrade complete
3         Fri Dec  4 16:56:24 2026  deployed    shop-0.1.0  1.0          Rollback to 1
Shop (dev)
```

A rollback is a new revision (3) with revision 1's manifests. Helm keeps each revision as a Secret in the namespace (`kubectl -n shop-dev get secret -l owner=helm`). `helm test` runs the Pods annotated `helm.sh/hook: test`: a smoke test that ships with the chart.

## Exercise 5: Dependencies, read in a real chart

```bash
helm show chart ~/lab/charts/argo-cd-*.tgz | grep -A4 '^dependencies'
```

**Expected:**

```
dependencies:
- condition: redis-ha.enabled
  name: redis-ha
  repository: https://dandydeveloper.github.io/charts/
  version: 4.38.0
```

A chart can depend on other charts, each switched on by a `condition` value. `helm dependency update` downloads them into `charts/` and pins them in `Chart.lock`. Our chart keeps Redis as its own template instead: a dependency is worth it when someone else maintains the subchart. You'll install this Argo CD chart in M19.

## Exercise 6: Push to OCIR, install on OKE

**6.1 Package.**

```bash
helm package ./shop
ls -l shop-0.1.0.tgz
```

**6.2 Create the chart repository and log in.** Same registry, namespace and compartment as M2 Exercise 9:

```bash
NS=$(oci os ns get --query data --raw-output)
REG=ocir.ap-hyderabad-1.oci.oraclecloud.com
CLUSTER=$(kubectl config view --minify --context oke -o jsonpath='{.users[0].user.exec.args}' | grep -o 'ocid1.cluster[^"]*')
COMP=$(oci ce cluster get --cluster-id "$CLUSTER" --query 'data."compartment-id"' --raw-output)
oci artifacts container repository create --compartment-id "$COMP" --display-name "student$NN/charts/shop"
read -rsp 'Auth token: ' TOKEN; echo
printf '%s' "$TOKEN" | helm registry login "$REG" -u "$NS/Training/train-user$NN" --password-stdin
unset TOKEN
```

**Expected:** the repository JSON (`"display-name": "student$NN/charts/shop"`, `"is-public": false`), then `Login Succeeded`.

You can't view the M2 auth token again in the Console. If you didn't keep it, generate a new one (a user can hold two), then **wait 2-5 minutes** before logging in: a brand-new token is refused with `401 ... Unauthorized` at first, the same lag as a new API key. A refused login writes nothing.

Check where Helm stored the login:

```bash
ls -l ~/.config/helm/registry/config.json
grep -o '"ocir[^"]*"' ~/.config/helm/registry/config.json
```

**Expected:** `-rw-------`, and one entry `"ocir.ap-hyderabad-1.oci.oraclecloud.com"`. Why it matters: Helm keeps its own login file, separate from Podman's. It is only base64-encoded (protected by the file mode), and it survives a reboot, unlike Podman's login in `$XDG_RUNTIME_DIR`. Logging out of one doesn't log you out of the other.

**6.3 Push and inspect.**

```bash
helm push shop-0.1.0.tgz oci://$REG/$NS/student$NN/charts
helm show chart oci://$REG/$NS/student$NN/charts/shop --version 0.1.0
```

**Expected** (about a second for the push):

```
Pushed: ocir.ap-hyderabad-1.oci.oraclecloud.com/<ns>/student07/charts/shop:0.1.0
Digest: sha256:…
Pulled: ocir.ap-hyderabad-1.oci.oraclecloud.com/<ns>/student07/charts/shop:0.1.0
Digest: sha256:…
apiVersion: v2
appVersion: "1.0"
description: The course's two-tier shop (web + Redis), packaged in M18
name: shop
type: application
version: 0.1.0
```

An OCI registry stores charts the same way it stores images: the repository is `…/charts/shop`, the tag is the chart version. No separate chart server, and the same OCIR permissions and scanning apply.

**6.4 Install from OCIR on OKE.**

```bash
helm --kube-context oke install shop oci://$REG/$NS/student$NN/charts/shop --version 0.1.0 \
  -n student$NN --no-hooks \
  --set web.image.repository=$REG/$NS/student$NN/web \
  --set 'imagePullSecrets[0].name=ocir-pull' \
  --set redis.enabled=false --set web.title="Shop on OKE"
kubectl --context oke rollout status deploy/shop-web
kubectl --context oke run curl --rm -i --restart=Never --image=$REG/$NS/student$NN/web:1.0 --overrides='{"spec":{"imagePullSecrets":[{"name":"ocir-pull"}]}}' -- \
  python -c "import urllib.request,json;print(json.load(urllib.request.urlopen('http://shop-web/api/info'))['title'])"
```

**Expected** (the rollout takes about 10 seconds):

```
Pulled: ocir.ap-hyderabad-1.oci.oraclecloud.com/<ns>/student07/charts/shop:0.1.0
NAME: shop
NAMESPACE: student07
STATUS: deployed
REVISION: 1
deployment "shop-web" successfully rolled out
Shop on OKE
```

The chart, the image and the pull Secret all come from OCIR. `--no-hooks` and `redis.enabled=false` keep OKE from pulling busybox and Redis from Docker Hub: 25 students behind one NAT gateway would hit its pull limit. Without Redis the page still works (M2), but `/readyz` would answer 503 forever because it pings Redis (M3). So the chart's readiness probe uses `/healthz` when `redis.enabled` is false; look for the `if .Values.redis.enabled` in `templates/web-deployment.yaml`. The test Pod uses your own web image for the same reason.

## Break-fix challenge

```bash
sed -i '0,/nindent 8/s//nindent 4/' shop/templates/web-deployment.yaml
helm upgrade shop ./shop -n shop-dev -f shop/values-dev.yaml
```

**Symptom:** the upgrade fails before anything reaches the cluster. Find the broken line and fix it.

<details><summary>Hint</summary>

`helm lint ./shop`, then `helm template shop ./shop --debug | sed -n '20,40p'` shows the rendered YAML even when it's invalid.

</details>

<details><summary>Answer</summary>

```
Error: UPGRADE FAILED: YAML parse error on shop/templates/web-deployment.yaml: error converting YAML to JSON: yaml: line 24: mapping values are not allowed in this context
[ERROR] templates/web-deployment.yaml: unable to parse YAML: error converting YAML to JSON: yaml: line 24: mapping values are not allowed in this context
```

`--debug` shows the rendered Pod template:

```
  template:
    metadata:
      labels:
    app.kubernetes.io/name: shop
    app.kubernetes.io/instance: shop
        app.kubernetes.io/component: web
```

The selector labels are indented 4 instead of 8, so they land at the wrong level of the YAML tree. The line number (24) is in the *rendered* output, not in the template (line 19). Fix: change that `nindent 4` back to `nindent 8` (line 19), or copy the file from `solution/` again: `cp ~/lab/course/m18/solution/shop/templates/web-deployment.yaml shop/templates/`. Then `helm lint ./shop` and upgrade. (Don't search for the first `nindent 4`: line 6, the object's own labels, correctly uses 4.)

</details>

## Clean-up

```bash
helm --kube-context oke uninstall shop -n student$NN
helm uninstall shop -n shop-dev
helm uninstall shop -n shop-prod
kubectl delete namespace shop-dev shop-prod
helm registry logout "$REG"
```

Keep `~/lab/work/m18/shop/` and the OCIR repository `student$NN/charts/shop`: M19 delivers this chart with Argo CD, and M20 installs it from OCIR again.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `Error: INSTALLATION FAILED: cannot re-use a name that is still in use` | a release `shop` already exists in that namespace | `helm list -n <ns>`; `helm uninstall` or `helm upgrade` |
| `values don't meet the specifications of the schema` | a typo or a wrong type in values | read the path it names, e.g. `/web` |
| `mapping values are not allowed` / `did not find expected key` | wrong `nindent` | `helm template … --debug` and count the spaces |
| Redis password changes on every upgrade | `lookup` doesn't work in `helm template` or client dry runs | expected there; real installs keep it |
| `helm registry login`: `authenticating to "<registry>": ... response status code 401: authentication error: Unauthorized` | wrong or not-yet-active auth token, username without `/Training/`, or `NN` empty | `echo "$NS/Training/train-user$NN"`; wait 2-5 minutes after generating a token; generate a new one if you lost it |
| OKE Pods `0/1 Running`, events `Readiness probe failed: ... 503` | your chart's readiness probe is `/readyz` while `redis.enabled=false` | copy `templates/web-deployment.yaml` from `~/lab/course/m18/solution/` again (6.4 explains the `if`), package, push, reinstall |
| `helm push`: `unauthorized` or `denied` | not logged in, wrong username, or repository missing | 6.2; username `<ns>/Training/train-user$NN`; repo `student$NN/charts/shop` in oke-lab |
| OKE Pod `ImagePullBackOff` | missing `imagePullSecrets` or wrong repository | `--set 'imagePullSecrets[0].name=ocir-pull'`; check the image path |
