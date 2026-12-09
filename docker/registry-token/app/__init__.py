"""Axiome registry token service (SI-043 placeholder, FR100).

Issues short-lived, repository + action scoped bearer tokens for the Axiome
`distribution` registry's token auth (FR99). A local/on-prem seed of the
token-issuing surface; the control plane (SI-043) absorbs it once built —
see `axiome-infra/docker-compose.external-exec.yml` for the deployment note.
"""
