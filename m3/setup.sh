#!/usr/bin/env bash
# lab start m3 - catch-up: Metrics Server (M1) and localhost/web:1.0 built and loaded into kind (M2).
# M3 itself creates its namespace, Redis and the web tier by hand (Exercise 1.1).
source "$(dirname "$0")/../lib/catchup.sh"
cu_context
cu_metrics_server
cu_web_image 1.0
cu_done
