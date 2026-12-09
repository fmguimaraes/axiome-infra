"""Parse the Docker registry token-auth `scope` query parameter (FR100).

Format (one or more, space-separated): `<type>:<name>:<action>[,<action>...]`
e.g. `repository:client/org-a/foo:push,pull`. See the distribution project's
token-auth spec; only `repository` scopes exist in this feature.
"""
from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class RepositoryScope:
    resource_type: str
    name: str
    actions: tuple[str, ...]


def parse_scopes(raw_scope: str) -> list[RepositoryScope]:
    """Parse zero or more space-separated scope tokens; malformed ones are dropped."""
    scopes: list[RepositoryScope] = []
    for token in raw_scope.split():
        parts = token.split(":", 2)
        if len(parts) != 3:
            continue
        resource_type, name, actions_raw = parts
        actions = tuple(a for a in actions_raw.split(",") if a)
        scopes.append(RepositoryScope(resource_type, name, actions))
    return scopes
