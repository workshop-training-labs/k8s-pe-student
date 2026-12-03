#!/usr/bin/env bash
# lab start m5 - catch-up: Metrics Server and localhost/web:1.0 + 1.1 in kind.
# M5 itself creates Redis and the web tier by hand (Exercise 1.1). DRAFT.
source "$(dirname "$0")/../lib/catchup.sh"
cu_context
cu_metrics_server
cu_web_image 1.0
cu_web_image 1.1
cu_done
