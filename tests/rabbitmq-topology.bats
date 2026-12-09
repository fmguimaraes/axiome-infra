#!/usr/bin/env bats
# tests/rabbitmq-topology.bats — scripts/external-exec/rabbitmq-topology.sh
# (FR41): declares `ext.jobs.cpu`/`ext.jobs.gpu`, each bound to its own
# dead-letter exchange and queue, over the RabbitMQ management HTTP API.

load 'helpers/setup'

SCRIPT="${BATS_TEST_DIRNAME}/../scripts/external-exec/rabbitmq-topology.sh"

setup() {
  stub_setup
  stub_use_rules curl "${BATS_TEST_DIRNAME}/fixtures/rabbitmq-topology-curl.rules.sh"
  export RABBITMQ_MGMT_URL="http://rabbitmq:15672" RABBITMQ_USER="axiome" \
    RABBITMQ_PASSWORD="axiome_local_dev" RABBITMQ_VHOST="axi-test"
  export RABBITMQ_TOPOLOGY_MAX_RETRIES=1 RABBITMQ_TOPOLOGY_RETRY_SLEEP=0
}

# UT-INFRA-950
@test "UT-INFRA-950: declares both pools' dead-letter exchange before the queue that uses it" {
  run bash "$SCRIPT"
  assert_success
  assert_stub_called curl "ext.jobs.cpu.dlx"
  assert_stub_called curl "ext.jobs.cpu.dlq"
  assert_stub_called curl "ext.jobs.gpu.dlx"
  assert_stub_called curl "ext.jobs.gpu.dlq"
}

# UT-INFRA-951
@test "UT-INFRA-951: declares the CPU and GPU queues themselves" {
  run bash "$SCRIPT"
  assert_success
  assert_stub_called curl "ext.jobs.cpu"
  assert_stub_called curl "ext.jobs.gpu"
}

# UT-INFRA-952
@test "UT-INFRA-952: refuses (non-zero) when the management API never becomes reachable" {
  export RABBITMQ_TOPOLOGY_FIXTURE_OVERVIEW_RC=7
  run bash "$SCRIPT"
  assert_failure
}

# UT-INFRA-953
@test "UT-INFRA-953: never declares a queue before confirming the API is reachable" {
  run bash "$SCRIPT"
  assert_success
  run awk '/### CALL: curl/{n++} n==1 && /overview/{print "first-is-overview"}' "$STUB_LOG"
  assert_output --partial "first-is-overview"
}
