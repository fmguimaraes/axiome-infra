"""Sign Docker registry token-auth JWTs (FR100, FR44)."""
from __future__ import annotations

import time
import uuid

import jwt

from .config import Settings
from .scope import RepositoryScope


def access_claim(scope: RepositoryScope, granted_actions: set[str]) -> list[dict]:
    if not granted_actions:
        return []
    ordered = [a for a in scope.actions if a in granted_actions]
    return [{"type": scope.resource_type, "name": scope.name, "actions": ordered}]


def build_claims(settings: Settings, subject: str, access: list[dict], now: float | None = None) -> dict:
    """Standard docker/distribution token claims, `exp` driven by `settings.ttl_seconds`."""
    issued_at = int(now if now is not None else time.time())
    return {
        "iss": settings.issuer,
        "sub": subject,
        "aud": settings.audience,
        "exp": issued_at + settings.ttl_seconds,
        "nbf": issued_at,
        "iat": issued_at,
        "jti": str(uuid.uuid4()),
        "access": access,
    }


def sign_token(claims: dict, private_key_pem: str) -> str:
    """RS256-sign the claims (verified on the registry side by the matching public cert)."""
    return jwt.encode(claims, private_key_pem, algorithm="RS256")
