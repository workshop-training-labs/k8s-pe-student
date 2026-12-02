"""K8s PE demo web tier: a small FastAPI app backed by Redis.

Used from M2 to the capstone. It is built to make Kubernetes behaviour visible:
  * environment variables are read ONCE at start-up  -> a ConfigMap change in env
    only shows after the Pod restarts
  * GREETING_FILE is read on EVERY request             -> a ConfigMap mounted as a
    volume shows the change after the kubelet syncs it (no restart)
  * /healthz never touches Redis (liveness), /readyz does (readiness) - see M3
"""
import html
import os
import socket
import time

import redis
from fastapi import FastAPI, Response
from fastapi.responses import HTMLResponse

# --- read once at start-up (environment variables) ---------------------------
STARTED_AT = time.strftime("%Y-%m-%d %H:%M:%S %Z")
SETTINGS = {
    "APP_TITLE": os.getenv("APP_TITLE", "K8s PE demo"),
    "APP_COLOR": os.getenv("APP_COLOR", "#2b6cb0"),
    "APP_VERSION": os.getenv("APP_VERSION", "dev"),
    "REDIS_HOST": os.getenv("REDIS_HOST", "redis"),
    "REDIS_PORT": os.getenv("REDIS_PORT", "6379"),
    "GREETING_FILE": os.getenv("GREETING_FILE", "/etc/web/greeting.txt"),
}
REDIS_PASSWORD = os.getenv("REDIS_PASSWORD") or None   # from a Secret; never shown

POD = {
    "pod": os.getenv("POD_NAME", socket.gethostname()),
    "node": os.getenv("NODE_NAME", "unknown"),
    "pod_ip": os.getenv("POD_IP", "unknown"),
    "namespace": os.getenv("POD_NAMESPACE", "unknown"),
}

app = FastAPI(title=SETTINGS["APP_TITLE"], docs_url="/docs", redoc_url=None)
_redis = None


def redis_port(value):
    """Accept 6379 or tcp://10.96.x.x:6379.

    A Service named 'redis' makes Kubernetes inject REDIS_PORT=tcp://<ip>:6379 into
    every Pod in the namespace (service links), which would shadow our setting."""
    return int(str(value).rsplit(":", 1)[-1])


def get_redis():
    """One client per process; short timeouts so a missing Redis fails fast."""
    global _redis
    if _redis is None:
        _redis = redis.Redis(
            host=SETTINGS["REDIS_HOST"], port=redis_port(SETTINGS["REDIS_PORT"]),
            password=REDIS_PASSWORD, socket_connect_timeout=1, socket_timeout=1,
            decode_responses=True,
        )
    return _redis


def read_greeting():
    """Read on every request: shows ConfigMap volume updates without a restart."""
    try:
        with open(SETTINGS["GREETING_FILE"], encoding="utf-8") as f:
            return f.read().strip()
    except OSError:
        return "(no greeting file mounted)"


def count_hit():
    try:
        return get_redis().incr("hits"), None
    except redis.exceptions.RedisError as e:
        return None, f"Redis unavailable: {e.__class__.__name__}"


def info(hits=None, error=None):
    return {
        **POD,
        "title": SETTINGS["APP_TITLE"],
        "version": SETTINGS["APP_VERSION"],
        "color": SETTINGS["APP_COLOR"],
        "greeting": read_greeting(),
        "hits": hits,
        "redis_error": error,
        "started_at": STARTED_AT,
    }


@app.get("/", response_class=HTMLResponse)
def index():
    hits, error = count_hit()
    i = {k: html.escape(str(v)) if isinstance(v, str) else v for k, v in info(hits, error).items()}
    color = i["color"] if all(c.isalnum() or c in "#(),. %" for c in i["color"]) else "#2b6cb0"
    status = (f"<p class='err'>{i['redis_error']}</p>" if error
              else f"<p class='hits'>Visits: <b>{hits}</b></p>")
    return f"""<!doctype html><html><head><meta charset="utf-8">
<title>{i['title']}</title><style>
body{{font:16px/1.5 system-ui,sans-serif;margin:0;color:#1a202c}}
header{{background:{color};color:#fff;padding:24px 32px}}
main{{padding:16px 32px}} td{{padding:2px 16px 2px 0}} .err{{color:#c53030}}
.hits b{{font-size:28px}} code{{background:#edf2f7;padding:1px 4px}}
</style></head><body>
<header><h1 style="margin:0">{i['title']}</h1><div>version {i['version']}</div></header>
<main><p style="font-size:20px">{i['greeting']}</p>{status}
<table>
<tr><td>Pod</td><td><code>{i['pod']}</code></td></tr>
<tr><td>Node</td><td><code>{i['node']}</code></td></tr>
<tr><td>Pod IP</td><td><code>{i['pod_ip']}</code></td></tr>
<tr><td>Namespace</td><td><code>{i['namespace']}</code></td></tr>
<tr><td>Started</td><td><code>{i['started_at']}</code></td></tr>
</table></main></body></html>"""


@app.get("/api/info")
def api_info():
    hits, error = count_hit()
    return info(hits, error)


@app.get("/config")
def config():
    """Env values are a start-up snapshot; the greeting file is read now."""
    return {"env_at_startup": SETTINGS, "greeting_file_now": read_greeting(),
            "redis_password_set": REDIS_PASSWORD is not None}


@app.get("/healthz")
def healthz():
    """Liveness: is THIS process able to answer? Deliberately ignores Redis."""
    return {"status": "ok"}


@app.get("/readyz")
def readyz(response: Response):
    """Readiness: can this Pod do useful work right now? Needs Redis."""
    try:
        get_redis().ping()
        return {"status": "ready"}
    except redis.exceptions.RedisError as e:
        response.status_code = 503
        return {"status": "not ready", "reason": e.__class__.__name__}
