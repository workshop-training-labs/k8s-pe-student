# M12 · RBAC, ServiceAccounts and NetworkPolicy

Outline topic 4.3. You find out who you are to the API server, give a ServiceAccount exactly the rights a deploy pipeline needs, create a human user with a certificate, let a Pod call the API with its own short-lived token, and fence a namespace with NetworkPolicies so only the frontend can reach the database.

**Time:** about 1 hour 45 minutes.

**You need:** the kind cluster. No catch-up script: this module creates everything it uses.

> **DRAFT, not yet tested on a lab VM.** Blocks marked **Expected (draft)** describe what should happen; the test run replaces them with real output.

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

**Expected (draft):** `Username kubernetes-admin`, `Groups [kubeadm:cluster-admins system:authenticated]`. The group, not the user, is bound to `cluster-admin`: that's why `can-i '*' '*'` says `yes`. On OKE (M2), your identity was your OCI user, mapped by OKE, and bound only in `student$NN`.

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

**Expected (draft):** `yes`, `no`, `no`, `no`. The `--list` output shows the Role's rules plus a few that every authenticated identity gets (self-subject reviews, discovery). A **Role** is a list of allowed verbs on resources in one namespace; a **RoleBinding** gives it to subjects. There is no "deny": RBAC only adds permissions.

**2.2 Use it for real, with a short-lived token.**

```bash
TOKEN=$(kubectl -n team-a create token deployer --duration=1h)
echo $TOKEN | cut -d. -f2 | base64 -d 2>/dev/null | jq '{sub, aud, exp: (.exp|todate)}'
kubectl --token=$TOKEN -n team-a create deployment hello --image=docker.io/library/nginx:stable
kubectl --token=$TOKEN -n team-a get deploy,pods
kubectl --token=$TOKEN -n team-a get secrets
kubectl --token=$TOKEN get nodes
```

**Expected (draft):** the token is a JWT for `system:serviceaccount:team-a:deployer`, valid 1 hour. Create and list work; `secrets` and `nodes` fail with `Forbidden: … cannot list resource "secrets" in API group "" in the namespace "team-a"`. Read the error: it names the identity, verb, resource and namespace, which is exactly what a missing rule needs.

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

**Expected (draft):** the CSR goes `Pending` → `Approved,Issued`. The certificate's subject is `CN=jane, O=dev`, issued by the cluster CA (`CN=kubernetes`), valid 24 hours. **CN becomes the user name, O the group.**

```bash
kubectl config set-credentials jane --client-key=jane.key --client-certificate=jane.crt --embed-certs
kubectl config set-context jane@lab --cluster=kind-lab --user=jane --namespace=team-a
kubectl --context jane@lab get pods
kubectl create rolebinding dev-view --clusterrole=view --group=dev -n team-a
kubectl --context jane@lab get pods
kubectl --context jane@lab auth whoami
```

**Expected (draft):** first `Forbidden` (Jane is authenticated, not authorized), then the Pod list once the **group** `dev` has `view` in `team-a`. Binding groups rather than users means onboarding someone is just issuing them a credential with the right group.

**Why certificates are a poor fit for people:** they can't be revoked before they expire (Kubernetes has no CRL), and anyone with the key is Jane. Real clusters use OIDC (Keycloak in M14, OCI IAM on OKE) with short-lived tokens. Keep client certificates for break-glass admin access.

## Exercise 4: A Pod that calls the API (4.3)

```bash
kubectl apply -f 02-pod-reader.yaml
kubectl -n team-a wait --for=condition=Ready pod/inspector
kubectl -n team-a exec inspector -- ls /var/run/secrets/kubernetes.io/serviceaccount/
kubectl -n team-a exec inspector -- sh -c 'T=$(cat /var/run/secrets/kubernetes.io/serviceaccount/token); \
  curl -s --cacert /var/run/secrets/kubernetes.io/serviceaccount/ca.crt -H "Authorization: Bearer $T" \
  https://kubernetes.default.svc/api/v1/namespaces/team-a/pods | grep -o "\"name\": \"[^\"]*\"" | head -5'
kubectl -n team-a exec inspector -- sh -c 'T=$(cat /var/run/secrets/kubernetes.io/serviceaccount/token); \
  curl -s -o /dev/null -w "%{http_code}\n" --cacert /var/run/secrets/kubernetes.io/serviceaccount/ca.crt -H "Authorization: Bearer $T" \
  https://kubernetes.default.svc/api/v1/namespaces/team-a/secrets'
kubectl -n team-a get pod inspector -o jsonpath='{.spec.volumes[0].projected.sources[0].serviceAccountToken}{"\n"}'
```

**Expected (draft):** `ca.crt`, `namespace`, `token`. The Pod list works (ClusterRole `view` bound in `team-a`), secrets give `403` (`view` deliberately excludes Secrets). The token is **projected**: `expirationSeconds: 3607`, refreshed by the kubelet, bound to this Pod, useless once the Pod is deleted.

**Why it matters:** every Pod gets a token by default, even if it never calls the API. For workloads that don't need it set `automountServiceAccountToken: false`: one less credential to steal if the container is compromised. On OKE, the same projected tokens are what **workload identity** exchanges for OCI credentials (no API keys in Pods).

## Exercise 5: Built-in and aggregated ClusterRoles

```bash
kubectl get clusterrole view edit admin cluster-admin
kubectl get clusterrole view -o jsonpath='{.aggregationRule}{"\n"}' | jq .
kubectl describe clusterrole view | grep -E 'secrets|pods ' 
kubectl get clusterrole edit -o yaml | grep -B2 -A2 'secrets' | head
```

**Expected (draft):** `view`, `edit` and `admin` are **aggregated**: their rules are collected from other ClusterRoles carrying labels like `rbac.authorization.k8s.io/aggregate-to-view: "true"`, so CRD installers (KEDA, Istio, Argo CD) can extend them. `view` has no Secrets; `edit` can read and write them, which is why `edit` effectively includes reading every ServiceAccount token in the namespace.

## Exercise 6: NetworkPolicy (4.3)

**6.1 Wide open first.**

```bash
kubectl apply -f 03-netpol-app.yaml
kubectl -n shop wait --for=condition=Ready pod/frontend pod/intruder --timeout=90s
kubectl -n shop rollout status deploy/backend
kubectl -n shop exec frontend -- redis-cli -h backend PING
kubectl -n shop exec intruder -- redis-cli -h backend PING
kubectl -n default run outsider --rm -i --image=docker.io/library/redis:7 --restart=Never -- redis-cli -h backend.shop PING
```

**Expected (draft):** three `PONG`s. By default every Pod can reach every other Pod in the cluster, across namespaces.

**6.2 Default deny, then allow exactly what's needed.**

```bash
cat 04-netpol.yaml
kubectl apply -f 04-netpol.yaml
kubectl -n shop get networkpolicy
kubectl -n shop exec frontend -- redis-cli -h backend PING
kubectl -n shop exec intruder -- timeout 5 redis-cli -h backend PING; echo "exit $?"
kubectl -n default run outsider --rm -i --image=docker.io/library/redis:7 --restart=Never -- timeout 5 redis-cli -h backend.shop PING; echo "exit $?"
kubectl -n shop exec frontend -- timeout 5 redis-cli -h kube-dns.kube-system PING; echo "exit $?"
```

**Expected (draft):** `PONG` only from `frontend`. `intruder` and `outsider` time out (`exit 124`): their packets are dropped, not refused. `frontend` can resolve names (DNS allowed) but can't open anything else (the last test times out too).

| Policy | Selects | Effect |
|---|---|---|
| `default-deny` | every Pod in `shop` | nothing in, nothing out, unless another policy allows it |
| `allow-dns` | every Pod in `shop` | egress to CoreDNS on 53 |
| `backend-from-frontend` | backend | ingress from frontend Pods on 6379 |
| `frontend-to-backend` | frontend | egress to backend Pods on 6379 |

Policies are **additive allow-lists** per Pod: once any policy selects a Pod for a direction, only what some policy allows gets through. Both ends need a matching rule (egress on the client, ingress on the server) when both are under default deny.

**Why it matters:** NetworkPolicy is enforced by the **CNI plugin**, not by Kubernetes itself. kindnet enforces it; on OKE, flannel does **not**: you'd use the OCI VCN-Native Pod Networking CNI with NSGs, or install Calico for policy. A NetworkPolicy object on a cluster whose CNI ignores it is silently a no-op.

## Break-fix challenge

```bash
kubectl -n shop delete networkpolicy allow-dns
kubectl -n shop exec frontend -- timeout 10 redis-cli -h backend PING; echo "exit $?"
```

The frontend can no longer reach the backend, although `backend-from-frontend` and `frontend-to-backend` are unchanged. Explain why, and fix it **without** using an IP address.

<details><summary>Hint, then the fix</summary>

`redis-cli -h backend` has to resolve `backend` first, and DNS (UDP/TCP 53 to CoreDNS in `kube-system`) is egress like anything else. Under default deny, no DNS means no connection, whatever the other policies say. `kubectl -n shop exec frontend -- getent hosts backend` hangs. Put the DNS policy back: `kubectl apply -f 04-netpol.yaml`. "Default deny broke everything" is almost always DNS.

</details>

## Clean-up

```bash
kubectl delete ns shop team-a
kubectl delete csr jane
kubectl config delete-context jane@lab; kubectl config delete-user jane
rm -f jane.key jane.csr jane.crt
kubectl config current-context
```

**Expected (draft):** back on `kind-lab`. Deleting a namespace deletes its Roles, RoleBindings, ServiceAccounts (and their tokens) and NetworkPolicies with it.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `can-i` says `yes` but the real call is `Forbidden` | you tested a different namespace or subresource (`pods/log`, `pods/exec`) | `kubectl auth can-i --list -n <ns> --as=<subject>` |
| `error: You must be logged in to the server (Unauthorized)` with `--token` | token expired, or copied with a line break | create a new one |
| CSR stays `Pending` | not approved yet | `kubectl certificate approve jane` |
| `jane@lab` uses your admin rights | context points at the wrong user | `kubectl config view --minify --context jane@lab` |
| NetworkPolicy has no effect | the CNI doesn't enforce it, or the policy's `podSelector` matches nothing | `kubectl -n shop describe networkpolicy`; check labels |
| Everything times out after default deny | DNS egress missing | the `allow-dns` policy |
