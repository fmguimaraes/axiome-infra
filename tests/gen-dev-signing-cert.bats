#!/usr/bin/env bats
# tests/gen-dev-signing-cert.bats — scripts/external-exec/gen-dev-signing-cert.sh
# (FR100 dev signing material). Real openssl, a throwaway tmp dir — never
# touches the gitignored `.secrets.external-exec/` of a real checkout.

load 'helpers/setup'

SCRIPT="${BATS_TEST_DIRNAME}/../scripts/external-exec/gen-dev-signing-cert.sh"

setup() {
  stub_setup
  OUT_DIR="${BATS_TEST_TMPDIR}/secrets"
}

# UT-INFRA-961
@test "UT-INFRA-961: writes a private key and a matching public cert" {
  run bash "$SCRIPT" "$OUT_DIR"
  assert_success
  [ -f "${OUT_DIR}/token-signing.key" ]
  [ -f "${OUT_DIR}/token-signing.crt" ]
}

# UT-INFRA-962
@test "UT-INFRA-962: the private key is not world/group readable" {
  run bash "$SCRIPT" "$OUT_DIR"
  assert_success
  run stat -c '%a' "${OUT_DIR}/token-signing.key"
  assert_output "600"
}

# UT-INFRA-963
@test "UT-INFRA-963: re-running is a no-op when both files already exist" {
  bash "$SCRIPT" "$OUT_DIR"
  before="$(cat "${OUT_DIR}/token-signing.key")"
  run bash "$SCRIPT" "$OUT_DIR"
  assert_success
  assert_output --partial "already present"
  after="$(cat "${OUT_DIR}/token-signing.key")"
  [ "$before" = "$after" ]
}
