"""FastAPI entrypoint for the registry token service (FR100).

Implements the Docker/distribution token-auth GET `/token` endpoint: HTTP
Basic caller auth, deny-by-default scope policy, RS256-signed JWT with a
short TTL. Anonymous requests and requests for a scope the caller is not
entitled to get an empty `access` array — the registry then refuses the
operation (AC36).
"""
from __future__ import annotations

from functools import lru_cache

from fastapi import Depends, FastAPI, Request
from fastapi.responses import JSONResponse
from fastapi.security import HTTPBasic, HTTPBasicCredentials

from . import auth, policy, tokens
from .config import Settings, load_settings
from .scope import parse_scopes

app = FastAPI(title="axiome-registry-token")
_basic = HTTPBasic(auto_error=False)


@lru_cache(maxsize=1)
def get_settings() -> Settings:
    return load_settings()


def _private_key(settings: Settings) -> str:
    with open(settings.private_key_path, "r", encoding="utf-8") as handle:
        return handle.read()


def _caller_id(settings: Settings, credentials: HTTPBasicCredentials | None) -> str | None:
    if credentials is None:
        return None
    return auth.authenticate(settings, credentials.username, credentials.password)


def _granted_access(settings: Settings, caller_id: str, raw_scope: str) -> list[dict]:
    access: list[dict] = []
    for scope in parse_scopes(raw_scope):
        granted = policy.decide_actions(settings, caller_id, scope)
        access += tokens.access_claim(scope, granted)
    return access


@app.get("/healthz")
def healthz() -> dict:
    return {"status": "ok"}


@app.get("/token")
def issue_token(
    request: Request,
    scope: str = "",
    settings: Settings = Depends(get_settings),
    credentials: HTTPBasicCredentials | None = Depends(_basic),
) -> JSONResponse:
    caller_id = _caller_id(settings, credentials)
    if caller_id is None:
        return JSONResponse(status_code=401, content={"details": "unauthenticated"})
    access = _granted_access(settings, caller_id, scope) if scope else []
    claims = tokens.build_claims(settings, subject=caller_id, access=access)
    signed = tokens.sign_token(claims, _private_key(settings))
    return JSONResponse(
        {"token": signed, "access_token": signed, "expires_in": settings.ttl_seconds, "issued_at": claims["iat"]}
    )
