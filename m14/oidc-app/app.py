"""M14 - a tiny web app that signs users in with OpenID Connect (authorization code + PKCE).

It runs on the VM with Podman (not in kind) so that the browser and the app both reach
Keycloak at the same address, http://localhost:30091: the issuer in a token must match the
issuer the app expects."""
import os

from authlib.integrations.starlette_client import OAuth
from fastapi import FastAPI, Request
from fastapi.responses import HTMLResponse, RedirectResponse
from starlette.middleware.sessions import SessionMiddleware

ISSUER = os.environ["OIDC_ISSUER"]                 # http://localhost:30091/realms/shop
app = FastAPI()
app.add_middleware(SessionMiddleware, secret_key=os.environ["SESSION_SECRET"], https_only=False)
oauth = OAuth()
oauth.register(
    "keycloak",
    server_metadata_url=f"{ISSUER}/.well-known/openid-configuration",
    client_id=os.environ["OIDC_CLIENT_ID"],
    client_secret=os.environ["OIDC_CLIENT_SECRET"],
    client_kwargs={"scope": "openid profile email", "code_challenge_method": "S256"},
)


@app.get("/", response_class=HTMLResponse)
async def home(request: Request):
    user = request.session.get("user")
    if not user:
        return '<h1>Shop</h1><p><a href="/login">Sign in with Keycloak</a></p>'
    rows = "".join(f"<tr><td>{k}</td><td><code>{v}</code></td></tr>" for k, v in sorted(user.items()))
    return f"<h1>Hello {user.get('name', '?')}</h1><table>{rows}</table><p><a href='/logout'>Sign out</a></p>"


@app.get("/login")
async def login(request: Request):
    return await oauth.keycloak.authorize_redirect(request, str(request.url_for("callback")))


@app.get("/callback")
async def callback(request: Request):
    token = await oauth.keycloak.authorize_access_token(request)   # checks state, PKCE, signature, issuer, audience
    request.session["user"] = dict(token["userinfo"])
    return RedirectResponse("/")


@app.get("/logout")
async def logout(request: Request):
    request.session.clear()
    return RedirectResponse(f"{ISSUER}/protocol/openid-connect/logout?client_id={os.environ['OIDC_CLIENT_ID']}"
                            f"&post_logout_redirect_uri=http://localhost:8090/")
