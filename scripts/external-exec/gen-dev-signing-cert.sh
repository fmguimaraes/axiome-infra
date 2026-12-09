#!/usr/bin/env bash
# gen-dev-signing-cert.sh — one-time dev keypair for the registry token
# service (FR100). The registry verifies tokens against the public cert; the
# token service signs with the private key. Idempotent: does nothing if both
# files already exist. NEVER committed (see .gitignore).
set -euo pipefail

INFRA_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
OUT_DIR="${1:-${INFRA_DIR}/.secrets.external-exec}"
KEY="${OUT_DIR}/token-signing.key"
CRT="${OUT_DIR}/token-signing.crt"

mkdir -p "${OUT_DIR}"

if [ -f "${KEY}" ] && [ -f "${CRT}" ]; then
  echo "gen-dev-signing-cert: already present at ${OUT_DIR}, nothing to do"
  exit 0
fi

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "${KEY}" -out "${CRT}" \
  -subj "/CN=axiome-registry-token-dev" >/dev/null 2>&1

chmod 600 "${KEY}"
echo "gen-dev-signing-cert: wrote ${KEY} and ${CRT}"
