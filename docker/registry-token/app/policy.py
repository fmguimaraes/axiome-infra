"""Deny-by-default scope policy for the registry token service (FR44, FR100, EC47).

Given an authenticated caller id and the repository scopes it asked for,
decide the subset of actions it is actually granted. Any caller not
recognised by `config.Settings`, or any scope outside the three granted
shapes below, gets zero actions — the registry then refuses the operation.
"""
from __future__ import annotations

from .config import Settings
from .scope import RepositoryScope

_PUSH_PULL = {"push", "pull"}
_PULL_ONLY = {"pull"}


def _client_repo_org(settings: Settings, name: str) -> str | None:
    """`client/<org>/<image>` -> `<org>`; `None` if the shape doesn't match."""
    prefix = settings.client_repo_prefix
    if not name.startswith(prefix):
        return None
    remainder = name[len(prefix):]
    org, _, rest = remainder.partition("/")
    return org if org and rest else None


def _org_caller_grant(settings: Settings, caller_id: str, scope: RepositoryScope) -> set[str]:
    """FR44: a submit-permission holder may push/pull only its own `client/<org>/*`."""
    org = settings.org_caller_map.get(caller_id)
    if org is None or scope.resource_type != "repository":
        return set()
    if _client_repo_org(settings, scope.name) != org:
        return set()  # EC47: another organisation's repository is refused
    return _PUSH_PULL & set(scope.actions)


def _worker_grant(settings: Settings, scope: RepositoryScope) -> set[str]:
    """FR100: registered workers (and the vetting pipeline) pull only."""
    if scope.resource_type != "repository":
        return set()
    is_client_repo = scope.name.startswith(settings.client_repo_prefix)
    is_base_repo = scope.name.startswith(settings.base_image_repo_prefix)
    if not (is_client_repo or is_base_repo):
        return set()
    return _PULL_ONLY & set(scope.actions)


def _base_image_builder_grant(settings: Settings, scope: RepositoryScope) -> set[str]:
    """FR99/FR100: only Axiome's base-image build may push base-image repos."""
    if scope.resource_type != "repository":
        return set()
    if not scope.name.startswith(settings.base_image_repo_prefix):
        return set()
    return _PUSH_PULL & set(scope.actions)


def decide_actions(settings: Settings, caller_id: str, scope: RepositoryScope) -> set[str]:
    """Grant the subset of `scope.actions` this caller is entitled to (deny-by-default)."""
    if caller_id == settings.worker_caller:
        return _worker_grant(settings, scope)
    if caller_id == settings.base_image_builder_caller:
        return _base_image_builder_grant(settings, scope)
    return _org_caller_grant(settings, caller_id, scope)
