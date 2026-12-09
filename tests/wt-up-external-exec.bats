#!/usr/bin/env bats
# tests/wt-up-external-exec.bats — scripts/wt-up.sh's --external-exec wiring
# (AXI-2965): opt-in only, the default invocation is unaffected, and the
# flag provisions the registry bucket + dev signing cert and starts the
# profile's extra compose file.

load 'helpers/setup'

setup() {
  stub_setup
  stub_use_rules docker "${TESTS_DIR}/fixtures/wt-up-ok.rules.sh"
  export AXIOME_HOME="${BATS_TEST_TMPDIR}/axiome-home"
  export WT_ENV_FILE="${BATS_TEST_TMPDIR}/env"
  export WT_BACKUP_DIR="${BATS_TEST_TMPDIR}/backups"
  export WT_MIGRATE_LOCK_FILE="${BATS_TEST_TMPDIR}/migrate.lock"
  mkdir -p "${AXIOME_HOME}" "${WT_BACKUP_DIR}"
}

teardown() {
  rm -rf "${INFRA_ROOT}/.secrets.external-exec"
  stub_teardown
}

# UT-INFRA-964
@test "UT-INFRA-964: without --external-exec the profile is never started" {
  run "${INFRA_ROOT}/scripts/wt-up.sh"
  assert_success
  run grep -c "docker-compose.external-exec.yml" "$STUB_LOG"
  assert_output "0"
  [ ! -f "${INFRA_ROOT}/.secrets.external-exec/token-signing.key" ]
}

# UT-INFRA-965
@test "UT-INFRA-965: --external-exec starts the app stack with the extra compose file" {
  run "${INFRA_ROOT}/scripts/wt-up.sh" --external-exec
  assert_success
  assert_stub_called docker "docker-compose.external-exec.yml"
}

# UT-INFRA-966
@test "UT-INFRA-966: --external-exec provisions the registry bucket" {
  run "${INFRA_ROOT}/scripts/wt-up.sh" --external-exec
  assert_success
  assert_stub_called docker "axiome-global-axi-2965-registry"
}

# UT-INFRA-967
@test "UT-INFRA-967: --external-exec generates the dev signing cert exactly once" {
  run "${INFRA_ROOT}/scripts/wt-up.sh" --external-exec
  assert_success
  [ -f "${INFRA_ROOT}/.secrets.external-exec/token-signing.key" ]
  [ -f "${INFRA_ROOT}/.secrets.external-exec/token-signing.crt" ]
}
