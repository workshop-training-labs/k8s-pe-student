# M12 · RBAC, ServiceAccounts and NetworkPolicy

Outline topic 4.3. You find out who you are to the API server, give a ServiceAccount exactly the rights a deploy pipeline needs, create a human user with a certificate, let a Pod call the API with its own short-lived token, and fence a namespace with NetworkPolicies so only the frontend can reach the database.

**Time:** about 1 hour 45 minutes.

Key terms: [GLOSSARY.md#m12](../GLOSSARY.md#m12)

**You need:** the kind cluster. No catch-up script: this module creates everything it uses.

## Before you start

```bash
lab status
cp -r ~/lab/course/m12 ~/lab/work/ && cd ~/lab/work/m12
```

**The three questions the API server asks about every request:** **Authentication**, who are you (client certificate, bearer token, OIDC)? **Authorization**, may you do this verb on this resource here (RBAC)? **Admission**, is the object acceptable (quotas, policies, webhooks, M3 and M13)? Kubernetes has no user database: users exist only as names inside certificates or tokens. ServiceAccounts are the one kind of identity Kubernetes stores itself.

## Exercise 1: Who am I?

```bash
kubectl auth whoami
kubectl config view --minify -o jsonpath='{.users[0].name}{"\n"}'
kubectl get clusterrolebinding -o wide | grep -E 'cluster-admin|kubeadm:cluster-admins'
kubectl auth can-i '*' '*' --all-namespaces
```

**Expected:**

```
ATTRIBUTE                                           VALUE
Username                                            kubernetes-admin
Groups                                              [kubeadm:cluster-admins system:authenticated]
Extra: authentication.kubernetes.io/credential-id   [X509SHA256=da13ad59…]
kind-lab
cluster-admin            ClusterRole/cluster-admin   8h   system:masters
kubeadm:cluster-admins   ClusterRole/cluster-admin   8h   kubeadm:cluster-admins
yes
```

You authenticate with a client certificate (`X509SHA256=…`) whose subject says user `kubernetes-admin`, group `kubeadm:cluster-admins`. The **group**, not the user, is bound to `cluster-admin`: that's why `can-i '*' '*'` says `yes`. On OKE (M2), your identity was your OCI user, mapped by OKE, and bound only in `student$NN`.

## Exercise 2: A ServiceAccount for a deploy pipeline (4.3)

**2.1 Role and RoleBinding.**

```bash
cat 01-team-a.yaml
kubectl apply -f 01-team-a.yaml
SA=system:serviceaccount:team-a:deployer
kubectl auth can-i create deployments -n team-a --as=$SA
kubectl auth can-i delete pods -n team-a --as=$SA
kubectl auth can-i create deployments -n default --as=$SA
kubectl auth can-i get secrets -n team-a --as=$SA
kubectl auth can-i --list -n team-a --as=$SA | head -12
```

**Expected:** `yes`, `no`, `no`, `no`, then:

```
Resources                                       Non-Resource URLs   Resource Names   Verbs
selfsubjectreviews.authentication.k8s.io        []                  []               [create]
selfsubjectaccessreviews.authorization.k8s.io   []                  []               [create]
selfsubjectrulesreviews.authorization.k8s.io    []                  []               [create]
deployments.apps                                []                  []               [get list watch create update patch delete]
replicasets.apps                                []                  []               [get list watch create update patch delete]
pods/log                                        []                  []               [get list watch]
pods                                            []                  []               [get list watch]
                                                [/api/*]            []               [get]
...
```

The Role's rules plus a few that every authenticated identity gets (self-subject reviews, discovery URLs). A **Role** is a list of allowed verbs on resources in one namespace; a **RoleBinding** gives it to subjects. There is no "deny": RBAC only adds permissions.

**2.2 Use it for real, with a short-lived token.**

```bash
TOKEN=$(kubectl -n team-a create token deployer --duration=1h)
echo $TOKEN | cut -d. -f2 | base64 -d 2>/dev/null | jq '{sub, aud, exp: (.exp|todate)}'
kubectl --token=$TOKEN auth whoami | head -2
```

**Expected:**

```
{
  "sub": "system:serviceaccount:team-a:deployer",
  "aud": [
    "https://kubernetes.default.svc.cluster.local"
  ],
  "exp": "2026-12-04T00:36:47Z"
}
ATTRIBUTE   VALUE
Username    kubernetes-admin
```

The token is a JWT for the ServiceAccount, valid 1 hour. But `whoami` with `--token` still says **kubernetes-admin**: your kubeconfig user also has a client certificate, kubectl presents it during the TLS handshake, and the API server authenticates the certificate first. Tested this way, the deployer would seem to have every right. Put the token in a kubeconfig user of its own:

```bash
kubectl config set-credentials deployer --token=$TOKEN
kubectl config set-context deployer@lab --cluster=kind-lab --user=deployer --namespace=team-a
kubectl --context deployer@lab auth whoami | head -2
kubectl --context deployer@lab create deployment hello --image=docker.io/library/nginx:stable
kubectl --context deployer@lab rollout status deploy/hello
kubectl --context deployer@lab get secrets
kubectl --context deployer@lab get nodes
```

**Expected:**

```
Username    system:serviceaccount:team-a:deployer
deployment.apps/hello created
deployment "hello" successfully rolled out
Error from server (Forbidden): secrets is forbidden: User "system:serviceaccount:team-a:deployer" cannot list resource "secrets" in API group "" in the namespace "team-a"
Error from server (Forbidden): nodes is forbidden: User "system:serviceaccount:team-a:deployer" cannot list resource "nodes" in API group "" at the cluster scope
```

Read the error: it names the identity, verb, resource and namespace (or cluster scope), exactly what a missing rule needs. Check `auth whoami` whenever a permission test surprises you.

**Why it matters:** a CI/CD system (or Argo CD on Day 5) should never hold your admin kubeconfig. Give it a ServiceAccount scoped to the namespaces it deploys to, with short-lived tokens (`kubectl create token`, or OIDC federation from GitHub Actions/OCI DevOps) instead of long-lived secrets.

## Exercise 3: A human user with a client certificate (4.3)

```bash
openssl genrsa -out jane.key 2048
openssl req -new -key jane.key -out jane.csr -subj "/CN=jane/O=dev"
cat <<EOF | kubectl apply -f -
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata: {name: jane}
spec:
  request: $(base64 -w0 < jane.csr)
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: 86400
  usages: [client auth]
EOF
kubectl get csr jane
kubectl certificate approve jane
kubectl get csr jane -o jsonpath='{.status.certificate}' | base64 -d > jane.crt
openssl x509 -in jane.crt -noout -subject -issuer -enddate
```

**Expected:**

```
NAME   AGE   SIGNERNAME                            REQUESTOR          REQUESTEDDURATION   CONDITION
jane   0s    kubernetes.io/kube-apiserver-client   kubernetes-admin   24h                 Pending
certificatesigningrequest.certificates.k8s.io/jane approved
subject=O=dev, CN=jane
issuer=CN=kubernetes
notAfter=Dec  4 23:32:13 2026 GMT
```

The CSR goes from `Pending` to `Approved,Issued` (`kubectl get csr jane` again shows it). The certificate is issued by the cluster CA (`CN=kubernetes`) and valid 24 hours. **CN becomes the user name, O the group.**

```bash
kubectl config set-credentials jane --client-key=jane.key --client-certificate=jane.crt --embed-certs
kubectl config set-context jane@lab --cluster=kind-lab --user=jane --namespace=team-a
kubectl --context jane@lab get pods
kubectl create rolebinding dev-view --clusterrole=view --group=dev -n team-a
kubectl --context jane@lab get pods
kubectl --context jane@lab auth whoami
```

**Expected:**

```
Error from server (Forbidden): pods is forbidden: User "jane" cannot list resource "pods" in API group "" in the namespace "team-a"
rolebinding.rbac.authorization.k8s.io/dev-view created
NAME                     READY   STATUS    RESTARTS   AGE
hello-77f4776d96-67l5d   1/1     Running   0          2m
Username   jane
Groups     [dev system:authenticated]
```

First `Forbidden`: Jane is authenticated, not authorized. Then the Pod list, once the **group** `dev` has `view` in `team-a`. Binding groups rather than users means onboarding someone is just issuing them a credential with the right group.

**Why certificates are a poor fit for people:** they can't be revoked before they expire (Kubernetes has no CRL), and anyone with the key is Jane. Real clusters use OIDC (Keycloak in M14, OCI IAM on OKE) with short-lived tokens. Keep client certificates for break-glass admin access.

## Exercise 4: A Pod that calls the API (4.3)

```bash
kubectl apply -f 02-pod-reader.yaml
kubectl -n team-a wait --for=condition=Ready pod/inspector
kubectl -n team-a exec inspector -- ls /var/run/secrets/kubernetes.io/serviceaccount/
kubectl -n team-a exec inspector -- sh -c 'T=$(cat /var/run/secrets/kubernetes.io/serviceaccount/token); \
  curl -s --cacert /var/run/secrets/kubernetes.io/serviceaccount/ca.crt -H "Authorization: Bearer $T" \
  https://kubernetes.default.svc/api/v1/namespaces/team-a/pods | grep -o "\"kind\": \"PodList\""'
kubectl -n team-a exec inspector -- sh -c 'T=$(cat /var/run/secrets/kubernetes.io/serviceaccount/token); \
  curl -s -o /dev/null -w "%{http_code}\n" --cacert /var/run/secrets/kubernetes.io/serviceaccount/ca.crt -H "Authorization: Bearer $T" \
  https://kubernetes.default.svc/api/v1/namespaces/team-a/secrets'
kubectl -n team-a get pod inspector -o jsonpath='{.spec.volumes[0].projected.sources[0].serviceAccountToken}{"\n"}'
kubectl -n team-a exec inspector -- cat /var/run/secrets/kubernetes.io/serviceaccount/token | cut -d. -f2 | base64 -d 2>/dev/null | jq -c '{sub, exp: (.exp|todate), pod: .["kubernetes.io"].pod.name}'
```

**Expected:**

```
ca.crt
namespace
token
"kind": "PodList"
403
{"expirationSeconds":3607,"path":"token"}
{"sub":"system:serviceaccount:team-a:inspector","exp":"2027-12-03T23:37:23Z","pod":"inspector"}
```

The Pod list works (ClusterRole `view` bound in `team-a`); Secrets give `403` (`view` deliberately excludes Secrets). The token is **projected** and **bound** to this Pod: useless once the Pod is deleted. It asks for 3607 seconds, yet `exp` is a year away: the API server extends projected tokens by default (`--service-account-extend-token-expiration`) so that old clients which never re-read the file keep working, and it logs any use after the first hour. The kubelet still refreshes the file well before that: once 80% of the requested lifetime has passed (about 48 minutes here).

**Why it matters:** every Pod gets a token by default, even if it never calls the API. For workloads that don't need it set `automountServiceAccountToken: false`: one less credential to steal if the container is compromised. On OKE, the same projected tokens are what **workload identity** exchanges for OCI credentials (no API keys in Pods).

## Exercise 5: Built-in and aggregated ClusterRoles

```bash
kubectl get clusterrole view edit admin cluster-admin
kubectl get clusterrole view -o jsonpath='{.aggregationRule}{"\n"}' | jq .
kubectl describe clusterrole view | grep -E 'secrets|pods ' 
kubectl get clusterrole edit -o yaml | grep -B2 -A2 'secrets' | head
kubectl get clusterrole -l rbac.authorization.k8s.io/aggregate-to-view=true -o name
```

**Expected:** the four roles exist; `view`'s aggregation rule is `{"clusterRoleSelectors":[{"matchLabels":{"rbac.authorization.k8s.io/aggregate-to-view":"true"}}]}`; `describe` lists `pods [get list watch]` and no `secrets`; `edit` lists `secrets`; and two roles carry the label: `system:aggregate-to-view` and `system:metrics-server-aggregated-reader`.

`view`, `edit` and `admin` are **aggregated**: their rules are collected from other ClusterRoles carrying labels like `rbac.authorization.k8s.io/aggregate-to-view: "true"`, so add-ons can extend them: Metrics Server (M5) added `pods.metrics.k8s.io` to `view` this way, and KEDA, Istio and Argo CD do the same. `view` has no Secrets; `edit` can read and write them, which is why `edit` effectively includes reading every ServiceAccount token in the namespace.

## Exercise 6: NetworkPolicy (4.3)

**6.1 Wide open first.**

```bash
kubectl apply -f 03-netpol-app.yaml
kubectl -n shop wait --for=condition=Ready pod/frontend pod/intruder --timeout=90s
kubectl -n shop rollout status deploy/backend
until kubectl -n shop exec frontend -- redis-cli -h backend PING; do sleep 1; done
kubectl -n shop exec intruder -- redis-cli -h backend PING
kubectl -n default run outsider --image=docker.io/library/redis:7 -- sleep infinity
kubectl -n default wait --for=condition=Ready pod/outsider
kubectl -n default exec outsider -- redis-cli -h backend.shop PING
```

**Expected:** three `PONG`s. The first one may follow a `Could not connect to Redis at backend:6379: Connection refused`: for a second after the backend is Ready, kube-proxy's rules for the Service have no endpoint yet and reject the connection (M9); the loop retries. By default every Pod can reach every other Pod in the cluster, across namespaces.

**6.2 Default deny, then allow exactly what's needed.**

```bash
cat 04-netpol.yaml
kubectl apply -f 04-netpol.yaml
kubectl -n shop get networkpolicy
kubectl -n shop exec frontend -- redis-cli -h backend PING
kubectl -n shop exec intruder -- timeout 5 redis-cli -h backend PING; echo "exit $?"
kubectl -n default exec outsider -- timeout 5 redis-cli -h backend.shop PING; echo "exit $?"
kubectl -n shop exec frontend -- timeout 5 redis-cli -h kube-dns.kube-system PING; echo "exit $?"
```

**Expected:**

```
NAME                    POD-SELECTOR    AGE
allow-dns               <none>          0s
backend-from-frontend   tier=backend    0s
default-deny            <none>          0s
frontend-to-backend     tier=frontend   0s
PONG
command terminated with exit code 124
exit 124
command terminated with exit code 124
exit 124
command terminated with exit code 124
exit 124
```

`PONG` only from `frontend`. `intruder` and `outsider` time out (`exit 124` from `timeout`): their packets are dropped, not refused. `frontend` can resolve names (DNS is allowed) but can't open anything else: the last test, to CoreDNS on port 6379, times out too.

| Policy | Selects | Effect |
|---|---|---|
| `default-deny` | every Pod in `shop` | nothing in, nothing out, unless another policy allows it |
| `allow-dns` | every Pod in `shop` | egress to CoreDNS on 53 |
| `backend-from-frontend` | backend | ingress from frontend Pods on 6379 |
| `frontend-to-backend` | frontend | egress to backend Pods on 6379 |

Policies are **additive allow-lists** per Pod: once any policy selects a Pod for a direction, only what some policy allows gets through. Both ends need a matching rule (egress on the client, ingress on the server) when both are under default deny.

**Why it matters:** NetworkPolicy is enforced by the **CNI plugin**, not by Kubernetes itself. kindnet (kind's CNI) enforces it, as you just saw; on OKE, flannel does **not**, so you install Calico to enforce NetworkPolicy (Oracle documents this setup). The OCI VCN-Native Pod Networking CNI gives Pods VCN IP addresses, so network security groups (NSGs) can filter their traffic, but that is coarse filtering at the VCN level, not NetworkPolicy. A NetworkPolicy object on a cluster whose CNI ignores it is silently a no-op.

## Break-fix challenge

```bash
kubectl -n shop delete networkpolicy allow-dns
kubectl -n shop exec frontend -- timeout 10 redis-cli -h backend PING; echo "exit $?"
```

The frontend can no longer reach the backend (`exit 124` after 10 seconds), although `backend-from-frontend` and `frontend-to-backend` are unchanged. Explain why, and fix it **without** using an IP address.

<details><summary>Hint, then the fix</summary>

`redis-cli -h backend` has to resolve `backend` first, and DNS (UDP/TCP 53 to CoreDNS in `kube-system`) is egress like anything else. Under default deny, no DNS means no connection, whatever the other policies say. `kubectl -n shop exec frontend -- timeout 5 getent hosts backend` times out too, while the same `PING` to the Service's ClusterIP (`kubectl -n shop get svc backend`) answers `PONG`. Put the DNS policy back: `kubectl apply -f 04-netpol.yaml`. "Default deny broke everything" is almost always DNS.

</details>

## Clean-up

```bash
kubectl -n default delete pod outsider
kubectl delete ns shop team-a
kubectl delete csr jane
kubectl config delete-context jane@lab; kubectl config delete-user jane
kubectl config delete-context deployer@lab; kubectl config delete-user deployer
rm -f jane.key jane.csr jane.crt
kubectl config current-context
```

**Expected** (about 45 seconds): the last line says `kind-lab`. Deleting a namespace deletes its Roles, RoleBindings, ServiceAccounts (and their tokens) and NetworkPolicies with it.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| A ServiceAccount token seems to have admin rights | `kubectl --token=…` still sends your admin client certificate | `kubectl --token=… auth whoami`; use a kubeconfig user with only the token |
| `can-i` says `yes` but the real call is `Forbidden` | you tested a different namespace or subresource (`pods/log`, `pods/exec`) | `kubectl auth can-i --list -n <ns> --as=<subject>` |
| `error: You must be logged in to the server (Unauthorized)` with `--token` | token expired, or copied with a line break | create a new one |
| CSR stays `Pending` | not approved yet | `kubectl certificate approve jane` |
| `jane@lab` uses your admin rights | context points at the wrong user | `kubectl config view --minify --context jane@lab` |
| NetworkPolicy has no effect | the CNI doesn't enforce it, or the policy's `podSelector` matches nothing | `kubectl -n shop describe networkpolicy`; check labels |
| Everything times out after default deny | DNS egress missing | the `allow-dns` policy |
| `Connection refused` from `backend` right after apply | Redis not listening yet | `kubectl -n shop rollout status deploy/backend` (it has a readiness probe) |
