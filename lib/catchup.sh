# lib/catchup.sh - shared by the mN/setup.sh catch-up scripts ('lab start mN').
# Sourced, never run on its own. Every function only adds what is missing, so a
# setup.sh that uses them is safe to run twice. Runs as 'student', no sudo.
#
# Tested with m3/setup.sh on a lab VM (3 Dec 2026).

set -Eeuo pipefail
COURSE="${COURSE:-$HOME/lab/course}"
say() { printf '  - %s\n' "$*"; }

cu_context() {            # always work on kind, namespace default
  kubectl config use-context kind-lab >/dev/null
  kubectl config set-context kind-lab --namespace=default >/dev/null
}

cu_metrics_server() {     # M1 Exercise 6
  if kubectl -n kube-system get deploy metrics-server >/dev/null 2>&1 && \
     helm get values metrics-server -n kube-system 2>/dev/null | grep -q -- --kubelet-insecure-tls; then
    say "Metrics Server already installed"
  else
    say "installing Metrics Server from ~/lab/charts"
    helm upgrade --install metrics-server "$HOME"/lab/charts/metrics-server-*.tgz \
      --namespace kube-system --reset-values --set 'args={--kubelet-insecure-tls}' --wait >/dev/null
  fi
}

cu_web_image() {          # M2 Exercises 1.2 and 1.5: localhost/web:<tag> built and loaded into kind
  local tag="${1:-1.0}"
  # an image built before 4 Dec 2026 lacks the M3 teaching hooks (/chaos/*) or the
  # Redis fail-fast fix (NoBackoff: without it every request waits ~3.4 s when Redis is missing)
  # or /app/VERSION (before it, a cached build of 1.1 was identical to 1.0), or ?delay= (M10)
  if podman image exists "localhost/web:$tag" && \
     ! podman run --rm --entrypoint sh "localhost/web:$tag" -c \
         "grep -q NoBackoff /app/app/main.py && grep -q 'delay: float' /app/app/main.py && [ \"\$(cat /app/VERSION)\" = '$tag' ]" 2>/dev/null; then
    say "localhost/web:$tag is from an older course version - rebuilding it"
    podman rmi -f "localhost/web:$tag" >/dev/null
  fi
  if ! podman image exists "localhost/web:$tag"; then
    say "building localhost/web:$tag"
    podman build -q -t "localhost/web:$tag" --build-arg VERSION="$tag" "$COURSE/app/web" >/tmp/web-build.log 2>&1 \
      || { tail -20 /tmp/web-build.log; return 1; }
  fi
  local id; id=$(podman image inspect --format '{{.Id}}' "localhost/web:$tag" | cut -c1-13)
  # (read crictl's output first: 'crictl | grep -q' fails under pipefail when grep exits early)
  local inkind; inkind=$(podman exec lab-worker crictl images 2>/dev/null || true)
  if grep -qE "localhost/web +$tag +$id" <<<"$inkind"; then
    say "localhost/web:$tag already in kind"
  else
    say "loading localhost/web:$tag into kind"
    rm -f "/tmp/web-$tag.tar"
    podman save -q "localhost/web:$tag" -o "/tmp/web-$tag.tar"
    kind load image-archive "/tmp/web-$tag.tar" --name lab >/dev/null 2>&1
    rm -f "/tmp/web-$tag.tar"
  fi
}

cu_redis() {              # M2 Exercise 5.1: redis-auth Secret + Redis Deployment/Service in $1 (default: default)
  local ns="${1:-default}"
  kubectl get ns "$ns" >/dev/null 2>&1 || kubectl create ns "$ns" >/dev/null
  if ! kubectl -n "$ns" get secret redis-auth >/dev/null 2>&1; then
    say "creating Secret redis-auth in $ns"
    kubectl -n "$ns" create secret generic redis-auth \
      --from-literal=REDIS_PASSWORD="$(openssl rand -hex 12)" >/dev/null
  fi
  kubectl -n "$ns" apply -f "$COURSE/m2/04-redis.yaml" >/dev/null
  kubectl -n "$ns" rollout status deploy/redis --timeout=120s >/dev/null
  say "Redis running in $ns"
}

cu_clean_default() {      # remove leftovers of earlier modules from 'default' (never Secrets students made)
  kubectl delete deploy,svc,hpa,pdb -l course=k8s-pe --ignore-not-found >/dev/null 2>&1 || true
}

cu_done() { echo "Catch-up finished: $(kubectl config current-context), $(kubectl get nodes --no-headers | grep -cw Ready) nodes Ready."; }
