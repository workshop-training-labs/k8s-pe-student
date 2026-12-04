#!/usr/bin/env bash
# lab start m17 - DRAFT (publisher, 4 Dec 2026; untested). Catch-up: localhost/web:1.0 in kind.
# Fluent Bit and the log sink are installed by the module and removed in its clean-up.
source "$(dirname "$0")/../lib/catchup.sh"
cu_context
cu_web_image 1.0
cu_done
