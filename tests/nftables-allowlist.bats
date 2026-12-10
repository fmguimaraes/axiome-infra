#!/usr/bin/env bats
# tests/nftables-allowlist.bats — scripts/external-exec/nftables-allowlist.sh
# (FR42, NFR3). `render`/`check` only — NEVER `apply` against this host's
# real network namespace (standing test-run rule); `apply` just pipes
# `render`'s output into `nft -f -`, exercised indirectly by `render`'s own
# assertions below.

load 'helpers/setup'

SCRIPT="${BATS_TEST_DIRNAME}/../scripts/external-exec/nftables-allowlist.sh"

setup() {
  stub_setup
}

# UT-INFRA-954
@test "UT-INFRA-954: render drops all inbound except established/related" {
  run bash "$SCRIPT" render "rabbitmq:5672"
  assert_success
  assert_output --partial "type filter hook input priority 0; policy drop;"
  assert_output --partial "ct state established,related accept"
}

# UT-INFRA-955
@test "UT-INFRA-955: render allows only the configured destinations, by host and port" {
  run bash "$SCRIPT" render "rabbitmq:5672" "minio:9000"
  assert_success
  assert_output --partial 'ip daddr rabbitmq tcp dport 5672 accept'
  assert_output --partial 'ip daddr minio tcp dport 9000 accept'
}

# UT-INFRA-956
@test "UT-INFRA-956: render drops link-local instance-metadata addresses" {
  run bash "$SCRIPT" render "rabbitmq:5672"
  assert_success
  assert_output --partial "169.254.169.254/32"
  assert_output --partial "fd00:ec2::254/128"
}

# UT-INFRA-957
@test "UT-INFRA-957: render allows DNS so allowlisted hostnames still resolve" {
  run bash "$SCRIPT" render "rabbitmq:5672"
  assert_success
  assert_output --partial "udp dport 53 accept"
  assert_output --partial "tcp dport 53 accept"
}

# UT-INFRA-958
@test "UT-INFRA-958: check reports ACTIVE when the table is installed" {
  stub_use_rules nft "${BATS_TEST_DIRNAME}/fixtures/nftables-allowlist-nft.rules.sh"
  run bash "$SCRIPT" check
  assert_success
  assert_output "ACTIVE"
}

# UT-INFRA-959
@test "UT-INFRA-959: check reports INACTIVE (non-zero) when the table is absent" {
  stub_use_rules nft "${BATS_TEST_DIRNAME}/fixtures/nftables-allowlist-nft.rules.sh"
  export NFT_FIXTURE_LIST_TABLE_RC=1
  run bash "$SCRIPT" check
  assert_failure
  assert_output "INACTIVE"
}

# UT-INFRA-960
@test "UT-INFRA-960: an unknown subcommand prints usage and exits non-zero" {
  run bash "$SCRIPT" bogus
  assert_failure
}

# UT-INFRA-968
@test "UT-INFRA-968: render drops the Scaleway instance-metadata address (AXI-2979 review round 1)" {
  run bash "$SCRIPT" render "rabbitmq:5672"
  assert_success
  assert_output --partial "169.254.42.42/32"
}
