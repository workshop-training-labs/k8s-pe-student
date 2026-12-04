#!/usr/bin/env bash
# lab start m15 - catch-up: Metrics Server, localhost/web:1.0 in kind.
# APISIX, cert-manager and Keycloak are installed by the module and removed in its clean-up.
source "$(dirname "$0")/../lib/catchup.sh"
cu_context
cu_metrics_server
cu_web_image 1.0
cu_done
