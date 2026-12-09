"""Environment configuration for the registry token service (FR100).

Pure parsing functions — no I/O beyond `os.environ` — so policy/token tests
never need a running process (DI boundary for `main.py`).
"""
from __future__ import annotations

import os
from dataclasses import dataclass, field


def _parse_pairs(raw: str) -> dict[str, str]:
    """Parse ``"a:1,b:2"`` into ``{"a": "1", "b": "2"}``; blank-safe."""
    pairs: dict[str, str] = {}
    for item in raw.split(","):
        item = item.strip()
        if not item or ":" not in item:
            continue
        caller, value = item.split(":", 1)
        pairs[caller.strip()] = value.strip()
    return pairs


@dataclass(frozen=True)
class Settings:
    issuer: str
    audience: str
    ttl_seconds: int
    private_key_path: str
    # caller id -> organisation slug this caller may push/pull under client/<org>/* (FR44)
    org_caller_map: dict[str, str] = field(default_factory=dict)
    # caller secret -> caller id, resolved from HTTP Basic auth password (dev-mode auth)
    caller_secrets: dict[str, str] = field(default_factory=dict)
    worker_caller: str = "dev-worker-caller"
    base_image_builder_caller: str = "dev-base-image-builder"
    base_image_repo_prefix: str = "axiome/"
    client_repo_prefix: str = "client/"


def load_settings(env: dict[str, str] | None = None) -> Settings:
    """Build `Settings` from the process environment (or an injected `env`)."""
    env = env if env is not None else os.environ
    org_caller_map = _parse_pairs(env.get("TOKEN_SERVICE_ORG_CALLER_MAP", ""))
    caller_secrets = _parse_pairs(env.get("TOKEN_SERVICE_CALLER_SECRETS", ""))
    for caller in org_caller_map:
        caller_secrets.setdefault(caller, caller)
    worker_caller = env.get("TOKEN_SERVICE_WORKER_CALLER", "dev-worker-caller")
    caller_secrets.setdefault(worker_caller, worker_caller)
    base_builder = env.get("TOKEN_SERVICE_BASE_IMAGE_BUILDER_CALLER", "dev-base-image-builder")
    caller_secrets.setdefault(base_builder, base_builder)
    return Settings(
        issuer=env.get("TOKEN_SERVICE_ISSUER", "axiome-registry-token"),
        audience=env.get("TOKEN_SERVICE_AUDIENCE", "axiome-registry"),
        ttl_seconds=int(env.get("TOKEN_SERVICE_TTL_SECONDS", "300")),
        private_key_path=env.get("TOKEN_SERVICE_PRIVATE_KEY_PATH", "/certs/token-signing.key"),
        org_caller_map=org_caller_map,
        caller_secrets=caller_secrets,
        worker_caller=worker_caller,
        base_image_builder_caller=base_builder,
    )
