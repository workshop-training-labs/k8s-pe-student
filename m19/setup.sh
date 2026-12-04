#!/usr/bin/env bash
# lab start m19 - DRAFT (publisher, 4 Dec 2026; untested). Catch-up: Metrics Server (Exercise 5's HPA),
# localhost/web:1.0 in kind, and the finished M18 chart in ~/lab/work/m18/shop.
# Gitea and Argo CD are installed by the module and removed in its clean-up.
source "$(dirname "$0")/../lib/catchup.sh"
cu_context
cu_metrics_server
cu_web_image 1.0
if [ -f "$HOME/lab/work/m18/shop/Chart.yaml" ]; then
  say "M18 chart already in ~/lab/work/m18/shop"
else
  say "copying the finished M18 chart to ~/lab/work/m18/shop"
  mkdir -p "$HOME/lab/work/m18"
  cp -r "$COURSE/m18/solution/shop" "$HOME/lab/work/m18/"
fi
cu_done
