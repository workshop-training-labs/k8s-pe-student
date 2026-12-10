# M13 · TLS with cert-manager, and secrets from a secret manager with External Secrets

Outline topics 4.1 and 4.2. You build a small certificate authority with cert-manager, serve the web tier over HTTPS with a certificate that renews itself, then stop keeping passwords in YAML: External Secrets syncs them from a secret manager, first a simulated one on kind, then **OCI Vault** on OKE with no API keys anywhere, through workload identity.

**Time:** about 2 hours (kind: 1 h 20 min; OKE: 40 min).

Key terms: [GLOSSARY.md#m13](../GLOSSARY.md#m13)

**You need:** the baseline (kind cluster, `localhost/web:1.0` in kind; on OKE your namespace `student$NN` and your OCI CLI from M2). Behind? `lab start m13`.

> Exercises 1 to 3 and the break-fix are tested on kind. Exercise 4 (OCI Vault on OKE) was tested on 6 Dec 2026 on a student seat with the class cluster's ESO and IAM policy.

## Before you start

```bash
lab status
lab images m13                      # load this module's pre-pulled images into kind (1-3 min)
ls ~/lab/charts/cert-manager-*.tgz ~/lab/charts/external-secrets-*.tgz
cp -r ~/lab/course/m13 ~/lab/work/ && cd ~/lab/work/m13
```

## Exercise 1: cert-manager and a lab CA (4.1)

**1.1 Install.**

```bash
helm install cert-manager ~/lab/charts/cert-manager-*.tgz -n cert-manager --create-namespace \
  --set crds.enabled=true --wait
kubectl -n cert-manager get deploy
kubectl get crd | grep cert-manager.io
```

**Expected** (about 10 seconds):

```
NAME                      READY   UP-TO-DATE   AVAILABLE   AGE
cert-manager              1/1     1            1           11s
cert-manager-cainjector   1/1     1            1           11s
cert-manager-webhook      1/1     1            1           11s
certificaterequests.cert-manager.io   …
certificates.cert-manager.io          …
challenges.acme.cert-manager.io       …
clusterissuers.cert-manager.io        …
issuers.cert-manager.io               …
orders.acme.cert-manager.io           …
```

Three Deployments: `cert-manager` (the controller that issues and renews), `cert-manager-webhook` (validates your objects) and `cert-manager-cainjector` (injects CA bundles into webhooks and APIServices). Six CRDs; `orders` and `challenges` are for ACME (Let's Encrypt).

**1.2 Bootstrap a CA.**

```bash
cat 01-issuers.yaml
kubectl apply -f 01-issuers.yaml
kubectl -n cert-manager wait --for=condition=Ready certificate/lab-root-ca --timeout=60s
kubectl get clusterissuer
kubectl -n cert-manager get secret lab-root-ca -o jsonpath='{.data.tls\.crt}' | base64 -d > lab-root-ca.crt
openssl x509 -in lab-root-ca.crt -noout -subject -issuer -ext basicConstraints
```

**Expected:**

```
NAME         READY   AGE
lab-ca       True    0s
selfsigned   True    0s
subject=CN=K8s PE Lab Root CA
issuer=CN=K8s PE Lab Root CA
X509v3 Basic Constraints: critical
    CA:TRUE
```

Subject and issuer are the same: the root signed itself, and `CA:TRUE` lets it sign others. From now on `lab-ca` signs certificates for anything in the cluster.

**Issuers you'd use for real:** `ACME` (Let's Encrypt, with HTTP-01 or DNS-01 challenges) for public names; a company CA, Vault PKI or **OCI Certificates** for internal names. Only the `issuerRef` changes; Certificates look the same.

## Exercise 2: HTTPS for the web tier, renewed automatically (4.1)

**2.1 Request and use a certificate.**

```bash
kubectl apply -f 02-web-tls.yaml
kubectl wait --for=condition=Ready certificate/shop-tls --timeout=60s
kubectl get certificate,certificaterequest
kubectl get secret shop-tls -o jsonpath='{.type}{"\n"}'
kubectl rollout status deploy/web && kubectl rollout status deploy/tls-proxy
curl -s --cacert lab-root-ca.crt --resolve shop.lab:30443:127.0.0.1 https://shop.lab:30443/api/info | jq -r .title
curl -s -o /dev/null -w '%{http_code}\n' --resolve shop.lab:30443:127.0.0.1 https://shop.lab:30443/ ; echo "exit $?"
```

**Expected:**

```
NAME                                   READY   SECRET     AGE
certificate.cert-manager.io/shop-tls   True    shop-tls   0s
NAME                                            APPROVED   DENIED   READY   ISSUER   REQUESTER                                         AGE
certificaterequest.cert-manager.io/shop-tls-1   True                True    lab-ca   system:serviceaccount:cert-manager:cert-manager   0s
kubernetes.io/tls
deployment "web" successfully rolled out
deployment "tls-proxy" successfully rolled out
M13 behind TLS
000
exit 60
```

The certificate is issued within a second. The Secret has type `kubernetes.io/tls` (`tls.crt`, `tls.key`, `ca.crt`). With `--cacert`, curl trusts the chain and prints the title; without it, curl refuses (`000`, exit code 60: unknown issuer). That's exactly what browsers do with an unknown CA.

**2.2 Look at what was issued.**

```bash
echo | openssl s_client -connect 127.0.0.1:30443 -servername shop.lab 2>/dev/null | openssl x509 -noout -subject -issuer -ext subjectAltName -dates
kubectl get certificate shop-tls -o jsonpath='{.status.notAfter}{"  renew at "}{.status.renewalTime}{"\n"}'
```

**Expected:**

```
subject=
issuer=CN=K8s PE Lab Root CA
X509v3 Subject Alternative Name: critical
    DNS:shop.lab, DNS:www.shop.lab
notBefore=Dec  3 23:52:26 2026 GMT
notAfter=Dec  4 23:52:26 2026 GMT
2026-12-04T23:52:26Z  renew at 2026-12-04T15:52:26Z
```

An empty subject and two SANs: browsers ignore the CN, only SANs count. Valid 24 hours; renewal is scheduled 16 hours after issue (`renewBefore: 8h`).

**2.3 Force a renewal.**

```bash
SERIAL1=$(kubectl get secret shop-tls -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -serial)
kubectl patch certificate shop-tls --type merge -p '{"spec":{"renewBefore":"23h59m"}}'
kubectl wait --for=jsonpath='{.status.revision}'=2 certificate/shop-tls --timeout=90s
kubectl patch certificate shop-tls --type merge -p '{"spec":{"renewBefore":"8h"}}'
kubectl get certificaterequest
SERIAL2=$(kubectl get secret shop-tls -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -serial)
echo "$SERIAL1 -> $SERIAL2"
echo | openssl s_client -connect 127.0.0.1:30443 -servername shop.lab 2>/dev/null | openssl x509 -noout -serial
kubectl rollout restart deploy/tls-proxy && kubectl rollout status deploy/tls-proxy
echo | openssl s_client -connect 127.0.0.1:30443 -servername shop.lab 2>/dev/null | openssl x509 -noout -serial
```

`renewBefore: 23h59m` on a 24-hour certificate means "renew one minute after issue". The `wait` returns as soon as revision 2 is issued (at once if the certificate is already older than a minute), and restoring `8h` straight away stops it from renewing again every minute.

**Expected:**

```
certificate.cert-manager.io/shop-tls condition met
NAME         APPROVED   DENIED   READY   ISSUER   ...
shop-tls-2   True                True    lab-ca   ...
serial=4988D0F1D3E62EFDB248FB03209028FC297E05AC -> serial=7968EDFCA0C32C928AB45FE6E12D4E4D9260D735
serial=4988D0F1D3E62EFDB248FB03209028FC297E05AC
deployment "tls-proxy" successfully rolled out
serial=7968EDFCA0C32C928AB45FE6E12D4E4D9260D735
```

Request `shop-tls-2` (cert-manager keeps only the latest request by default), a new serial and a new key (`rotationPolicy: Always`). The Secret changed at once, but nginx read the files at start: it served the **old** serial until the restart. Ingress and Gateway controllers (M9, M15) watch the Secret and reload by themselves.

## Exercise 3: External Secrets on kind (4.2)

**Why?** In M2, `redis-auth` was created by hand and lived only in the cluster; in Git it would be base64, which is not encryption. The pattern teams use: the password lives in a **secret manager** (OCI Vault, HashiCorp Vault, AWS/Azure/GCP); **External Secrets Operator (ESO)** reads it and creates the Kubernetes Secret, and keeps it in sync. Git holds only a pointer.

**3.1 Install ESO.**

```bash
helm install external-secrets ~/lab/charts/external-secrets-*.tgz -n external-secrets --create-namespace --wait
kubectl -n external-secrets get deploy
kubectl get crd | grep -E 'externalsecrets|secretstores'
```

**Expected** (about 30 seconds): three Deployments `external-secrets`, `external-secrets-cert-controller` and `external-secrets-webhook`, all `1/1`, and the CRDs `clusterexternalsecrets`, `clustersecretstores`, `externalsecrets` and `secretstores` (`external-secrets.io`).

**3.2 A simulated secret manager.** The namespace `vault-sim` plays the role of the vault; ESO reads it with the Kubernetes provider. With OCI Vault (Exercise 4) only the `SecretStore` changes.

```bash
kubectl create ns vault-sim
kubectl -n vault-sim create secret generic shop-redis --save-config --from-literal=password="$(openssl rand -hex 12)"
kubectl apply -f 03-eso-local.yaml
sleep 5
kubectl get secretstore vault-sim
kubectl get externalsecret redis-auth
kubectl get secret redis-auth -o jsonpath='{.data.REDIS_PASSWORD}' | base64 -d; echo
kubectl get secret redis-auth -o jsonpath='{.metadata.ownerReferences[0].kind}{"\n"}'
```

**Expected:**

```
NAME        AGE   STATUS   CAPABILITIES   READY
vault-sim   6s    Valid    ReadWrite      True
NAME         STORETYPE     STORE       REFRESH INTERVAL   STATUS         READY   LAST SYNC
redis-auth   SecretStore   vault-sim   15s                SecretSynced   True    6s
e6f1…                     (the same 24 characters as vault-sim/shop-redis)
ExternalSecret
```

`redis-auth` holds the value from the "vault" and is owned by the ExternalSecret.

**3.3 Rotate at the source.**

```bash
kubectl -n vault-sim create secret generic shop-redis --from-literal=password=rotated-$(date +%s) --dry-run=client -o yaml | kubectl apply -f -
sleep 20; kubectl get secret redis-auth -o jsonpath='{.data.REDIS_PASSWORD}' | base64 -d; echo
kubectl delete secret redis-auth; sleep 20; kubectl get secret redis-auth
```

**Expected:** `rotated-<number>` (it arrived after 12 seconds, within the 15 s `refreshInterval`), then `secret "redis-auth" deleted` and the Secret listed again: ESO recreated it within a second (after the `sleep` its age shows about 20 s). Remember M2 6.5: Pods that read the password from env still need a restart. Tools like Reloader, or Argo CD (Day 5), automate that.

## Exercise 4: OCI Vault with workload identity on OKE (4.2)

The instructor has installed ESO on the OKE cluster, created a ServiceAccount `eso-reader` in your namespace, and added an IAM policy that lets **that ServiceAccount, in that namespace, in this cluster** read secrets in your seat compartment. No API key goes into the cluster.

**4.1 Create a vault, a key and a secret in your compartment** (Console alternative: **Identity & Security > Vault**, region India South (Hyderabad), your compartment).

```bash
export OCI_CLI_REGION=ap-hyderabad-1
COMP=<your seat compartment OCID from the slip>
VAULT=$(oci kms management vault create --compartment-id $COMP --display-name student$NN-vault --vault-type DEFAULT \
  --wait-for-state ACTIVE --query 'data.id' --raw-output)
MGMT=$(oci kms management vault get --vault-id $VAULT --query 'data."management-endpoint"' --raw-output)
KEY=$(oci kms management key create --compartment-id $COMP --display-name student$NN-key --endpoint $MGMT \
  --key-shape '{"algorithm":"AES","length":32}' --protection-mode SOFTWARE --wait-for-state ENABLED --query 'data.id' --raw-output)
oci vault secret create-base64 --compartment-id $COMP --vault-id $VAULT --key-id $KEY \
  --secret-name student$NN-api-key --secret-content-content "$(printf 'v1-%s' $(openssl rand -hex 8) | base64)" \
  --wait-for-state ACTIVE --query 'data.{name:"secret-name",state:"lifecycle-state"}'
```

**Expected:** the vault takes about 70 seconds to become ACTIVE, the key and the secret about 15-20 seconds each; the secret shows `"state": "ACTIVE"`. A `DEFAULT` vault with a `SOFTWARE` key is the low-cost option for a lab; production keys are usually `HSM`.

**4.2 Point ESO at it.**

```bash
kubectl --context oke get sa eso-reader
sed -e "s#<VAULT_OCID>#$VAULT#" -e "s#<SECRET_NAME>#student$NN-api-key#" oke/secretstore.yaml > oke/secretstore.mine.yaml
kubectl --context oke apply -f oke/secretstore.mine.yaml
kubectl --context oke get secretstore,externalsecret
kubectl --context oke get secret app-config -o jsonpath='{.data.API_KEY}' | base64 -d; echo
```

**Expected:** the ExternalSecret reaches `SecretSynced` / READY `True` within about 10 seconds, and the Secret holds `v1-…`. The SecretStore shows READY `True` with STATUS `ValidationUnknown`: the OCI provider doesn't test credentials up front when it uses workload identity. One or two `UpdateFailed ... could not get secret data from provider` warnings before `secret created` are normal while the first token is exchanged. The ESO Pod presented a token for `system:serviceaccount:student$NN:eso-reader`; OKE exchanged it for an OCI principal of type `workload`, and the policy `read secret-family … where request.principal.service_account = 'eso-reader'` allowed it. Workload identity needs an **Enhanced** OKE cluster (the class cluster is one); on a Basic cluster this token exchange isn't available.

**4.3 Rotate in OCI Vault.**

```bash
SID=$(oci vault secret list --compartment-id $COMP --name student$NN-api-key --all --query 'data[0].id' --raw-output)
oci vault secret update-base64 --secret-id $SID --secret-content-content "$(printf 'v2-%s' $(openssl rand -hex 8) | base64)" --query 'data."current-version-number"'
sleep 40; kubectl --context oke get secret app-config -o jsonpath='{.data.API_KEY}' | base64 -d; echo
```

**Expected:** version `2`, and within the 30 s refresh (about 10-15 s in practice) the Kubernetes Secret holds `v2-…`. Vault keeps every version; ESO can pin one (`remoteRef.version`) for controlled rollouts.

**4.4 Clean up OKE.**

```bash
kubectl --context oke delete -f oke/secretstore.mine.yaml
oci vault secret schedule-secret-deletion --secret-id $SID --time-of-deletion $(date -u -d '+2 days' +%Y-%m-%dT%H:%M:%SZ)
oci kms management vault schedule-deletion --vault-id $VAULT --time-of-deletion $(date -u -d '+7 days' +%Y-%m-%dT%H:%M:%SZ)
kubectl config use-context kind-lab
```

**Expected:** both deletions answer with the scheduled time and state `SCHEDULING_DELETION` (then `PENDING_DELETION`); the key goes with the vault. A secret's deletion date must be 1-30 days ahead and a vault's 7-30 days; exactly `+1 day` can be rejected with `ScheduledTimeOfDeletion is in invalid range` because a second has passed by the time OCI checks it, hence `+2 days`.

OCI never deletes vaults or secrets immediately: deletion is scheduled (7 days minimum for vaults) so a mistake can be undone.

## Break-fix challenge

```bash
kubectl patch externalsecret redis-auth --type json -p '[{"op":"replace","path":"/spec/data/0/remoteRef/key","value":"shop-redis-prod"}]'
kubectl -n vault-sim create secret generic shop-redis --from-literal=password=after-break --dry-run=client -o yaml | kubectl apply -f -
sleep 20; kubectl get secret redis-auth -o jsonpath='{.data.REDIS_PASSWORD}' | base64 -d; echo
```

The rotated password never arrives. Find out why with `kubectl get externalsecret` and `kubectl describe externalsecret redis-auth`, then fix it.

<details><summary>Hint, then the fix</summary>

`kubectl get externalsecret` shows `SecretSyncedError`, `READY False`. `describe` only says `UpdateFailed … could not get secret data from provider`; the reason is in the controller's log: `kubectl -n external-secrets logs deploy/external-secrets | grep shop-redis-prod` shows `error processing spec.data[0] (key: shop-redis-prod), err: Secret does not exist`. The Kubernetes Secret keeps its **last good value**: ESO never deletes or blanks a Secret because the source is unreachable, which keeps apps running but hides the failure, so monitor the `Ready` condition. Fix: `kubectl apply -f 03-eso-local.yaml`; `after-break` arrives at once, because the change triggers a sync.

</details>

## Clean-up

cert-manager and ESO are heavy components on kind: remove them.

```bash
kubectl delete -f 03-eso-local.yaml -f 02-web-tls.yaml --ignore-not-found
kubectl delete ns vault-sim --ignore-not-found
kubectl delete -f 01-issuers.yaml --ignore-not-found
helm uninstall external-secrets -n external-secrets --wait; kubectl delete ns external-secrets
helm uninstall cert-manager -n cert-manager --wait; kubectl delete ns cert-manager
kubectl get crd -o name | grep -E 'cert-manager.io|external-secrets.io' | xargs -r kubectl delete
rm -f lab-root-ca.crt
kubectl get crd | grep -cE 'cert-manager|external-secrets'
```

**Expected** (about 20 seconds): `0`. Helm doesn't remove CRDs a chart installed with `crds.enabled`, and deleting CRDs deletes every object of that kind: on a shared cluster, never do this casually.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `helm install cert-manager` times out | images not pre-pulled, or webhook not ready yet | `kubectl -n cert-manager get pods`; tell the instructor |
| Certificate stuck `Issuing` | issuer not Ready, or wrong `issuerRef.kind` | `kubectl describe certificate`, then `kubectl describe certificaterequest` |
| curl: `SSL certificate problem` | no `--cacert`, or connecting to an IP instead of `shop.lab` | use `--resolve shop.lab:30443:127.0.0.1` as written |
| `curl: (7) Failed to connect … 30443` | `tls-proxy` not Ready (Secret missing) | `kubectl get pods -l app=tls-proxy` |
| `curl` prints nothing right after apply | `web` not Ready yet (502 from nginx) | `kubectl rollout status deploy/web`, then again |
| `kubectl wait … revision` times out | `renewBefore` not patched, or the issuer isn't Ready | `kubectl describe certificate shop-tls` |
| SecretStore `InvalidProviderConfig` (kind) | `eso-reader` lacks RBAC in `vault-sim` | `kubectl -n vault-sim get rolebinding eso-reader` |
| OKE SecretStore not Valid: `NotAuthorizedOrNotFound` | policy not in place for your namespace, or wrong vault OCID/region | tell the instructor; `echo $VAULT` |
| `oci kms` commands fail with 404 for the key | used the wrong endpoint: keys use the vault's **management endpoint** | `--endpoint $MGMT` as written |
