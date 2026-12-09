#!/bin/sh
# rabbitmq-topology.sh — declare the external-job queue topology (FR41).
#
# Declares two durable queues, `ext.jobs.cpu` and `ext.jobs.gpu`, each bound
# to its own dead-letter exchange and queue, on the vhost given by
# RABBITMQ_VHOST. Idempotent (RabbitMQ's declare is itself idempotent given
# identical arguments) and runs over the management HTTP API only — no
# RabbitMQ client library needed, so the one-shot container stays tiny
# (curlimages/curl).
#
# Required env: RABBITMQ_MGMT_URL, RABBITMQ_USER, RABBITMQ_PASSWORD, RABBITMQ_VHOST
set -eu

: "${RABBITMQ_MGMT_URL:?}" "${RABBITMQ_USER:?}" "${RABBITMQ_PASSWORD:?}" "${RABBITMQ_VHOST:?}"

AUTH="${RABBITMQ_USER}:${RABBITMQ_PASSWORD}"
VHOST_ENC="$(printf '%s' "${RABBITMQ_VHOST}" | sed 's/\//%2F/g')"
BASE="${RABBITMQ_MGMT_URL}/api"

# Overridable only by tests (RABBITMQ_TOPOLOGY_MAX_RETRIES / _RETRY_SLEEP);
# production always gets the 60x2s default via the unset fallback.
wait_for_api() {
  i=0
  while [ "$i" -lt "${RABBITMQ_TOPOLOGY_MAX_RETRIES:-60}" ]; do
    if curl -sf -u "${AUTH}" "${BASE}/overview" >/dev/null 2>&1; then
      return 0
    fi
    i=$((i + 1))
    sleep "${RABBITMQ_TOPOLOGY_RETRY_SLEEP:-2}"
  done
  echo "rabbitmq-topology: management API never became reachable" >&2
  return 1
}

declare_exchange() {
  name="$1"
  curl -sf -u "${AUTH}" -X PUT "${BASE}/exchanges/${VHOST_ENC}/${name}" \
    -H 'content-type: application/json' \
    -d '{"type":"fanout","durable":true,"auto_delete":false}' >/dev/null
}

declare_queue() {
  name="$1"; args="$2"
  curl -sf -u "${AUTH}" -X PUT "${BASE}/queues/${VHOST_ENC}/${name}" \
    -H 'content-type: application/json' \
    -d "{\"durable\":true,\"auto_delete\":false,\"arguments\":${args}}" >/dev/null
}

bind_queue() {
  exchange="$1"; queue="$2"
  curl -sf -u "${AUTH}" -X POST "${BASE}/bindings/${VHOST_ENC}/e/${exchange}/q/${queue}" \
    -H 'content-type: application/json' -d '{}' >/dev/null
}

declare_pool() {
  pool="$1"  # cpu | gpu
  queue="ext.jobs.${pool}"
  dlx="ext.jobs.${pool}.dlx"
  dlq="ext.jobs.${pool}.dlq"
  declare_exchange "${dlx}"
  declare_queue "${dlq}" '{}'
  bind_queue "${dlx}" "${dlq}"
  declare_queue "${queue}" "{\"x-dead-letter-exchange\":\"${dlx}\"}"
  echo "rabbitmq-topology: declared ${queue} -> ${dlx} -> ${dlq}"
}

wait_for_api
declare_pool cpu
declare_pool gpu
echo "rabbitmq-topology: done (vhost=${RABBITMQ_VHOST})"
