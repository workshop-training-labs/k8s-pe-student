#!/usr/bin/env bash
# lab start m20 - DRAFT (publisher, 4 Dec 2026; untested). The capstone's platform, from scratch:
# Metrics Server, web images 1.0 and 1.1, cert-manager + lab CA, APISIX, Keycloak (realm shop,
# client shop-cli, user alice), Fluent Bit + log sink, Gitea (user student, empty repo shop-deploy)
# and Argo CD. Students deliver and wire the app themselves. Safe to run twice. Takes 8-12 minutes.
source "$(dirname "$0")/../lib/catchup.sh"
C="$COURSE"
cu_context
cu_metrics_server
cu_web_image 1.0
cu_web_image 1.1

hin() {  # hin <release> <namespace> <chart glob> [helm args...]: install once
  local rel=$1 ns=$2 chart=$3; shift 3
  if helm status "$rel" -n "$ns" >/dev/null 2>&1; then say "$rel already installed"; return; fi
  say "installing $rel"
  helm install "$rel" "$HOME"/lab/charts/$chart -n "$ns" --create-namespace "$@" --wait >/dev/null
}

hin cert-manager cert-manager 'cert-manager-*.tgz' --set crds.enabled=true
say "lab CA (ClusterIssuers selfsigned and lab-ca)"
yq 'select(.kind == "ClusterIssuer" or .metadata.name == "lab-root-ca")' "$C/m15/03-tls.yaml" | kubectl apply -f - >/dev/null
kubectl -n cert-manager wait --for=condition=Ready certificate/lab-root-ca --timeout=90s >/dev/null

hin apisix gateway 'apisix-*.tgz' -f "$C/m15/apisix-values.yaml"

kubectl create namespace identity --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n identity get secret kc-admin >/dev/null 2>&1 || \
  kubectl -n identity create secret generic kc-admin --from-literal=password="$(openssl rand -hex 10)" >/dev/null
hin keycloak identity 'keycloakx-*.tgz' -f "$C/m15/keycloak-values.yaml"
kubectl -n identity rollout status statefulset/keycloak-keycloakx --timeout=300s >/dev/null
KC="kubectl -n identity exec -i keycloak-keycloakx-0 -- /opt/keycloak/bin/kcadm.sh"
$KC config credentials --server http://localhost:8080 --realm master --user admin \
  --password "$(kubectl -n identity get secret kc-admin -o jsonpath='{.data.password}' | base64 -d)" >/dev/null 2>&1
if ! $KC get realms/shop >/dev/null 2>&1; then
  say "Keycloak realm shop, client shop-cli, user alice"
  $KC create realms -s realm=shop -s enabled=true >/dev/null
  $KC create clients -r shop -s clientId=shop-cli -s publicClient=true -s directAccessGrantsEnabled=true -s standardFlowEnabled=false >/dev/null
  $KC create users -r shop -s username=alice -s enabled=true -s email=alice@shop.lab -s emailVerified=true -s firstName=Alice -s lastName=Admin >/dev/null
  $KC set-password -r shop --username alice --new-password Shop-alice-2026 >/dev/null
fi

kubectl create namespace logging --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl apply -f "$C/m17/02-log-sink.yaml" >/dev/null
hin fluent-bit logging 'fluent-bit-*.tgz' -f "$C/m17/fluent-bit-values.yaml"

kubectl create namespace git --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl apply -f "$C/m19/01-gitea.yaml" >/dev/null
kubectl -n git rollout status deploy/gitea --timeout=180s >/dev/null
if ! kubectl -n git get secret git-student >/dev/null 2>&1; then
  say "Gitea user student and repo shop-deploy (password in Secret git/git-student)"
  pw=$(openssl rand -hex 10)
  kubectl -n git exec deploy/gitea -- gitea admin user create --username student --password "$pw" \
    --email student@shop.lab --admin --must-change-password=false >/dev/null
  kubectl -n git create secret generic git-student --from-literal=password="$pw" >/dev/null
  kubectl -n git exec deploy/gitea -- curl -s -u "student:$pw" -X POST -H 'Content-Type: application/json' \
    -d '{"name":"shop-deploy","private":false,"default_branch":"main"}' http://localhost:3000/api/v1/user/repos >/dev/null
fi

hin argocd argocd 'argo-cd-*.tgz' -f "$C/m19/argocd-values.yaml"

if [ ! -f "$HOME/lab/work/m19/shop-deploy/shop/Chart.yaml" ]; then
  say "shop chart into ~/lab/work/m19/shop-deploy (from m18/solution)"
  mkdir -p "$HOME/lab/work/m19/shop-deploy"
  cp -r "$C/m18/solution/shop" "$HOME/lab/work/m19/shop-deploy/"
fi
cu_done
