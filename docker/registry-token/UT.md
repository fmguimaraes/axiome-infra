# Registry token service — UT registry

SI-043 placeholder (FR100), AXI-2965 (epic AXI-2957, Area E). A local/on-prem
seed of the token-issuing surface; absorbed into the real control-plane
service (SI-043, `axiome-back/apps/control-plane/**`, not yet built) later —
see `axiome-infra/docker-compose.external-exec.yml`'s deployment note. Tag
`CTRL` (SI-043's registered tag in `software-items.md`). Run with
`.venv/bin/python -m pytest tests -q` after `pip install -r requirements.txt
pytest httpx` into a local `.venv` (pins must match `requirements.txt` — the
ambient system `starlette`/`httpx` pair on this dev host is mismatched).

| ID | File | Description |
|----|------|-------------|
| UT-CTRL-001 | test_scope.py | parses a single `repository:<name>:<actions>` scope |
| UT-CTRL-002 | test_scope.py | parses multiple space-separated scopes |
| UT-CTRL-003 | test_scope.py | an empty scope string yields no entries |
| UT-CTRL-004 | test_scope.py | a malformed scope token is dropped |
| UT-CTRL-005 | test_policy.py | an org caller is granted push+pull on its own `client/<org>/*` (FR44) |
| UT-CTRL-006 | test_policy.py | an org caller is refused another organisation's repository (EC47) |
| UT-CTRL-007 | test_policy.py | an org caller is granted only the actions it asked for |
| UT-CTRL-008 | test_policy.py | an unknown caller is refused (deny-by-default) |
| UT-CTRL-009 | test_policy.py | a worker caller may pull a client repository (FR100) |
| UT-CTRL-010 | test_policy.py | a worker caller may pull a base-image repository |
| UT-CTRL-011 | test_policy.py | a worker caller may never push |
| UT-CTRL-012 | test_policy.py | the base-image builder caller may push a base-image repository |
| UT-CTRL-013 | test_policy.py | the base-image builder caller may not push a client repository |
| UT-CTRL-014 | test_tokens.py | an empty grant yields no `access` entry |
| UT-CTRL-015 | test_tokens.py | a grant preserves the requested action order |
| UT-CTRL-016 | test_tokens.py | `build_claims` sets `exp` from the configured TTL |
| UT-CTRL-017 | test_tokens.py | a signed token verifies against its matching public key |
| UT-CTRL-018 | test_tokens.py | a signed token is refused by a different key |
| UT-CTRL-019 | test_auth.py | the correct shared secret resolves the caller id |
| UT-CTRL-020 | test_auth.py | a wrong secret is refused |
| UT-CTRL-021 | test_auth.py | an unknown caller is refused |
| UT-CTRL-022 | test_auth.py | missing credentials are refused |
| UT-CTRL-023 | test_main.py | `/healthz` reports ok |
| UT-CTRL-024 | test_main.py | an unauthenticated `/token` request is refused (401) |
| UT-CTRL-025 | test_main.py | a wrong secret on `/token` is refused (401) |
| UT-CTRL-026 | test_main.py | a correctly scoped request grants push+pull on the caller's own org (AC36) |
| UT-CTRL-027 | test_main.py | a request for another organisation's repository grants no access (EC47, AC36) |
