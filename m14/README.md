# M14 · Identity: OpenLDAP, Keycloak and OpenID Connect

Outline topic 4.4, plus the LDAP note. You run a company directory (OpenLDAP), put Keycloak in front of it as the identity provider, read the tokens it issues, and sign in to a small web app with OpenID Connect, as an LDAP user, with group membership arriving as a claim.

**Time:** about 2 hours.

**You need:** the kind cluster. Behind? `lab start m14`. OpenLDAP and Keycloak are installed here and removed in the clean-up.

> **DRAFT, not yet tested on a lab VM.** Blocks marked **Expected (draft)** describe what should happen; the test run replaces them with real output.

## Before you start

```bash
lab status
lab images m14                      # load this module's pre-pulled images into kind (1-3 min)
ls ~/lab/charts/openldap-stack-ha-*.tgz ~/lab/charts/keycloakx-*.tgz
cp -r ~/lab/course/m14 ~/lab/work/ && cd ~/lab/work/m14
kubectl create namespace identity
kubectl config set-context --current --namespace=identity
```

**Who does what.** **LDAP** is a directory: it stores people, groups and passwords, and answers "is this password right?" and "who is in this group?". **Keycloak** is an identity provider: it shows the login page, checks the password (here, against LDAP), and issues signed **tokens** that apps trust. **OpenID Connect (OIDC)** is the protocol between app, browser and Keycloak. Apps never see a password; they see a token, and check its signature.

## Exercise 1: A directory with OpenLDAP

**1.1 Install.**

```bash
kubectl create secret generic ldap-admin \
  --from-literal=LDAP_ADMIN_PASSWORD="$(openssl rand -hex 10)" \
  --from-literal=LDAP_CONFIG_ADMIN_PASSWORD="$(openssl rand -hex 10)"
cat openldap-values.yaml
helm install openldap ~/lab/charts/openldap-stack-ha-*.tgz -f openldap-values.yaml --wait
kubectl get pods,svc -l app.kubernetes.io/instance=openldap
```

**Expected (draft):** one Pod `openldap-0` Running and a Service `openldap` on 389 (LDAP) and 636 (LDAPS). The values turn replication and the extra tools off: the chart's defaults (3 replicas, a password self-service app) are sized for production.

**1.2 Load people and groups.**

```bash
LDAP_PW=$(kubectl get secret ldap-admin -o jsonpath='{.data.LDAP_ADMIN_PASSWORD}' | base64 -d)
kubectl port-forward svc/openldap 1389:389 >/dev/null & sleep 2
ldapadd -x -H ldap://127.0.0.1:1389 -D cn=admin,dc=shop,dc=lab -w "$LDAP_PW" -f users.ldif
for u in alice bob carol; do ldappasswd -x -H ldap://127.0.0.1:1389 -D cn=admin,dc=shop,dc=lab -w "$LDAP_PW" -s "Shop-$u-2026" uid=$u,ou=people,dc=shop,dc=lab; done
ldapsearch -x -H ldap://127.0.0.1:1389 -D cn=admin,dc=shop,dc=lab -w "$LDAP_PW" -b dc=shop,dc=lab '(objectClass=groupOfNames)' cn member
ldapwhoami -x -H ldap://127.0.0.1:1389 -D uid=bob,ou=people,dc=shop,dc=lab -w Shop-bob-2026
```

**Expected (draft):** seven `adding new entry` lines (2 OUs, 3 people, 2 groups), the two groups with their members, and `dn:uid=bob,ou=people,dc=shop,dc=lab`: Bob's password works for a **bind**, which is how anything checks an LDAP password.

## Exercise 2: Keycloak as the identity provider (4.4)

**2.1 Install.**

```bash
kubectl create secret generic kc-admin --from-literal=password="$(openssl rand -hex 10)"
cat keycloak-values.yaml
helm install keycloak ~/lab/charts/keycloakx-*.tgz -f keycloak-values.yaml
kubectl rollout status statefulset/keycloak-keycloakx --timeout=300s
curl -s localhost:30091/realms/master/.well-known/openid-configuration | jq '{issuer, authorization_endpoint, token_endpoint, jwks_uri}'
```

**Expected (draft):** Keycloak takes 1-2 minutes to start. The discovery document lists the endpoints every OIDC client uses, with `issuer` `http://localhost:30091/realms/master`. `start-dev` means an embedded database and plain HTTP: fine for a lab, never for production (there: a real database, TLS, and `start --optimized`).

Open **http://localhost:30091** in Chrome on the desktop and sign in as `admin` with `kubectl get secret kc-admin -o jsonpath='{.data.password}' | base64 -d`. Keep the console open: everything you create below appears there.

**2.2 A realm and a client, with the admin CLI.**

```bash
KC="kubectl exec -i keycloak-keycloakx-0 -- /opt/keycloak/bin/kcadm.sh"
$KC config credentials --server http://localhost:8080 --realm master --user admin \
  --password "$(kubectl get secret kc-admin -o jsonpath='{.data.password}' | base64 -d)"
$KC create realms -s realm=shop -s enabled=true
CID=$($KC create clients -r shop -i -s clientId=shop-web -s publicClient=false \
  -s standardFlowEnabled=true -s directAccessGrantsEnabled=true \
  -s 'redirectUris=["http://localhost:8090/callback"]' \
  -s 'attributes={"post.logout.redirect.uris":"http://localhost:8090/"}')
echo "client id: $CID"
$KC create clients/$CID/protocol-mappers/models -r shop -s name=groups -s protocol=openid-connect \
  -s protocolMapper=oidc-group-membership-mapper \
  -s 'config={"claim.name":"groups","full.path":"false","id.token.claim":"true","access.token.claim":"true","userinfo.token.claim":"true"}'
CLIENT_SECRET=$($KC get clients/$CID/client-secret -r shop | jq -r .value)
echo "secret is ${#CLIENT_SECRET} characters"
```

**Expected (draft):** realm `shop` and client `shop-web` appear in the console. A **realm** is a separate user space with its own login page and signing keys (one per application domain or tenant); a **client** is an application allowed to ask for tokens, with its allowed redirect URIs. The group mapper puts group names into tokens as a `groups` claim.

**2.3 Connect Keycloak to LDAP (user federation).**

```bash
LID=$($KC create components -r shop -i -s name=shop-ldap -s providerId=ldap \
  -s providerType=org.keycloak.storage.UserStorageProvider \
  -s 'config.vendor=["other"]' -s 'config.editMode=["READ_ONLY"]' -s 'config.enabled=["true"]' \
  -s 'config.connectionUrl=["ldap://openldap.identity.svc.cluster.local:389"]' \
  -s 'config.authType=["simple"]' -s 'config.bindDn=["cn=admin,dc=shop,dc=lab"]' \
  -s "config.bindCredential=[\"$LDAP_PW\"]" \
  -s 'config.usersDn=["ou=people,dc=shop,dc=lab"]' -s 'config.userObjectClasses=["inetOrgPerson"]' \
  -s 'config.usernameLDAPAttribute=["uid"]' -s 'config.rdnLDAPAttribute=["uid"]' -s 'config.uuidLDAPAttribute=["entryUUID"]')
$KC create components -r shop -s name=groups -s providerId=group-ldap-mapper \
  -s providerType=org.keycloak.storage.ldap.mappers.LDAPStorageMapper -s parentId=$LID \
  -s 'config."groups.dn"=["ou=groups,dc=shop,dc=lab"]' -s 'config."group.name.ldap.attribute"=["cn"]' \
  -s 'config."group.object.classes"=["groupOfNames"]' -s 'config."membership.ldap.attribute"=["member"]' \
  -s 'config."membership.attribute.type"=["DN"]' -s 'config.mode=["READ_ONLY"]'
$KC create user-storage/$LID/sync?action=triggerFullSync -r shop
$KC get users -r shop --fields username,email | jq -c '.[]'
$KC get groups -r shop --fields name | jq -c '.[]'
```

**Expected (draft):** the sync reports 3 users added. Keycloak now lists alice, bob and carol (read-only, from LDAP) and the groups `shop-admins` and `shop-staff`. Passwords stay in LDAP: at each login, Keycloak binds to LDAP as the user, exactly as `ldapwhoami` did.

**Why it matters:** this is how most companies connect cloud-native apps to an existing directory (Active Directory is LDAP too): the apps speak OIDC, Keycloak speaks LDAP, nobody migrates passwords.

## Exercise 3: Read a token (4.4)

```bash
TOKEN=$(curl -s -X POST localhost:30091/realms/shop/protocol/openid-connect/token \
  -d grant_type=password -d client_id=shop-web -d "client_secret=$CLIENT_SECRET" \
  -d username=alice -d password=Shop-alice-2026 -d scope=openid | jq -r .access_token)
echo "$TOKEN" | cut -d. -f1 | base64 -d 2>/dev/null | jq .
echo "$TOKEN" | cut -d. -f2 | tr '_-' '/+' | base64 -d 2>/dev/null | jq '{iss, sub, aud, azp, exp: (.exp|todate), preferred_username, email, groups}'
curl -s localhost:30091/realms/shop/protocol/openid-connect/certs | jq '.keys[] | {kid, alg, use}'
```

**Expected (draft):** the header names the signing algorithm (`RS256`) and a `kid` that matches one of the realm's public keys at `/certs`. The payload holds the issuer `http://localhost:30091/realms/shop`, Alice's username and email, `groups: ["shop-admins","shop-staff"]`, and an expiry 5 minutes away. Anyone can read a token; only Keycloak's private key can **sign** one, and apps check the signature with the public key from `/certs`.

The `password` grant is used here only to look at a token from the terminal: real apps never handle the user's password (it's deprecated in OAuth 2.1). They use the **authorization code** flow, next.

## Exercise 4: Sign in to an app with OIDC (4.4)

```bash
cat oidc-app/app.py | head -30
podman build -t localhost/oidc-app:1.0 oidc-app/
podman rm -f oidc-app 2>/dev/null
podman run -d --name oidc-app --network host \
  -e OIDC_ISSUER=http://localhost:30091/realms/shop -e OIDC_CLIENT_ID=shop-web \
  -e OIDC_CLIENT_SECRET="$CLIENT_SECRET" -e SESSION_SECRET="$(openssl rand -hex 16)" \
  localhost/oidc-app:1.0
sleep 3; curl -s localhost:8090/
```

**Expected (draft):** the build takes 1-2 minutes (pip). The app answers with a "Sign in with Keycloak" link. It runs on the VM, not in kind, so that the browser and the app reach Keycloak at the **same** address: the issuer in the token must be exactly the issuer the app was told.

In Chrome on the desktop open **http://localhost:8090**, choose **Sign in with Keycloak**, and log in as **bob** (`Shop-bob-2026`), then sign out and log in as **alice**.

**Expected (draft):** Keycloak's login page for realm `shop`; after login the app shows the claims: Bob with no groups, Alice with `shop-admins` and `shop-staff`. The address bar shows the dance: `/login` → Keycloak `…/auth?…&code_challenge=…` → `/callback?state=…&code=…` → `/`.

```bash
podman logs oidc-app | tail -6
```

**What happened in those redirects:** the app sent the browser to Keycloak with a **state** (against forged callbacks) and a **PKCE code challenge** (so a stolen code is useless). Keycloak authenticated the user against LDAP and sent the browser back with a one-time **code**. The app exchanged the code, plus its client secret and the PKCE verifier, for tokens over a back channel, and checked the ID token's signature, issuer, audience and expiry before trusting a single claim.

**Where this goes next:** M15 puts the same Keycloak in front of APIs (APISIX validates tokens, so services don't have to), and M19 signs into Argo CD with it. On OKE, OCI IAM Identity Domains play Keycloak's role, and Kubernetes itself can accept OIDC tokens for `kubectl` (structured authentication configuration).

## Break-fix challenge

```bash
$KC update clients/$CID -r shop -s 'redirectUris=["http://localhost:8091/callback"]'
```

Signing in to http://localhost:8090 now fails on Keycloak's page. Read the message, find the cause in the client's settings (console or `$KC get clients/$CID -r shop --fields redirectUris`), and fix it.

<details><summary>Hint, then the fix</summary>

Keycloak shows `Invalid parameter: redirect_uri`. The app asks to come back to `http://localhost:8090/callback`, which is no longer in the client's allowed list. Keycloak refuses to send a code anywhere that isn't registered: that is what stops an attacker from redirecting codes to their own site. Fix: `$KC update clients/$CID -r shop -s 'redirectUris=["http://localhost:8090/callback"]'`. Never use a wildcard `*` redirect in production.

</details>

## Clean-up

```bash
podman rm -f oidc-app; podman rmi localhost/oidc-app:1.0
kill %1 2>/dev/null
helm uninstall keycloak openldap --wait
kubectl config set-context --current --namespace=default
kubectl delete namespace identity
```

**Expected (draft):** the namespace and everything in it (Secrets, PVCs if any) are gone, and your context is back on `default`.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `openldap-0` `ImagePullBackOff` | module images not loaded | `lab images m14` |
| `ldapadd: Can't contact LDAP server` | port-forward not running | start it again (Ex 1.2, line 2) |
| `ldapadd: Already exists (68)` | users.ldif loaded twice | fine; go on |
| Keycloak Pod restarts during start | memory limit too low, or the liveness probe fires before start-up ends | `kubectl describe pod keycloak-keycloakx-0`; wait, it usually settles |
| `kcadm: HTTP 401` | credentials not configured, or the admin Secret changed | redo `config credentials` |
| LDAP sync adds 0 users | wrong `usersDn` or bind password | console: User federation > shop-ldap > Test connection / Test authentication |
| App: `invalid_client` | client secret wrong | read it again (Ex 2.2) and restart the container |
| App: `mismatching_state` | cookies from an earlier attempt | open a private window |
| Token has no `groups` | mapper missing, or sync before the group mapper existed | add the mapper; sync again |
