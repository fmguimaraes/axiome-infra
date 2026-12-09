"""HTTP Basic caller authentication for the token service (dev-mode, FR97 precursor).

Each caller id authenticates with a static shared secret from
`Settings.caller_secrets` (env-configured). This is a local/on-prem dev seed;
production wires caller identity to the control plane's own credential issuer
instead of a shared-secret table.
"""
from __future__ import annotations

import secrets

from .config import Settings


def authenticate(settings: Settings, username: str | None, password: str | None) -> str | None:
    """Return the caller id on a match, else `None` (unknown caller or bad secret)."""
    if not username or not password:
        return None
    expected = settings.caller_secrets.get(username)
    if expected is None or not secrets.compare_digest(expected, password):
        return None
    return username
