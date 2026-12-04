#!/usr/bin/env bash
# lab start m13 - catch-up: Metrics Server and localhost/web:1.0 in kind. DRAFT.
# cert-manager and External Secrets are installed by the module and removed in its clean-up.
source "$(dirname "$0")/../lib/catchup.sh"
cu_context
cu_metrics_server
cu_web_image 1.0
cu_done
