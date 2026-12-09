# shellcheck shell=bash
# Fixture for the curl stub — AXI-2965 scripts/external-exec/rabbitmq-topology.sh.
# RABBITMQ_TOPOLOGY_FIXTURE_OVERVIEW_RC controls the `/api/overview` reachability
# probe's exit code (default 0 = reachable); every declare/bind call succeeds.
stub_respond() {
  case "$1" in
    *"/api/overview"*) return "${RABBITMQ_TOPOLOGY_FIXTURE_OVERVIEW_RC:-0}" ;;
    *"/api/exchanges/"*) return 0 ;;
    *"/api/queues/"*) return 0 ;;
    *"/api/bindings/"*) return 0 ;;
    *) return 99 ;;
  esac
}
