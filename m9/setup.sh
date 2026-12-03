#!/usr/bin/env bash
# lab start m9 - catch-up: Metrics Server, localhost/web:1.0 and 1.1 in kind. DRAFT.
source "$(dirname "$0")/../lib/catchup.sh"
cu_context
cu_metrics_server
cu_web_image 1.0
cu_web_image 1.1
cu_done
