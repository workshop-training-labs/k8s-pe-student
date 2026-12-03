#!/usr/bin/env bash
# lab start m7 - catch-up: Metrics Server (as a Helm release) and localhost/web:1.0 in kind. DRAFT.
source "$(dirname "$0")/../lib/catchup.sh"
cu_context
cu_metrics_server
cu_web_image 1.0
cu_done
