#!/usr/bin/env bash
# lab start m18 - DRAFT (publisher, 4 Dec 2026; untested). Catch-up: localhost/web:1.0 in kind.
# OKE prerequisites (context oke, OCIR repo student$NN/web with web:1.0, Secret ocir-pull) come from M2.
source "$(dirname "$0")/../lib/catchup.sh"
cu_context
cu_web_image 1.0
cu_done
