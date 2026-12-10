#!/usr/bin/env bash
# nftables-allowlist.sh — worker-host egress allowlist (FR42, NFR3, FR108).
#
# Installs one nft table, `axiome_worker_egress`, that:
#   - drops all inbound connections except replies to the worker's own
#     outbound connections (established/related);
#   - allows outbound only to the configured destinations (RabbitMQ,
#     bio-compute, object storage, the Axiome registry, the configured key
#     provider, and the DNS resolver needed to reach them by name) plus DNS;
#   - drops every other outbound connection, INCLUDING link-local
#     instance-metadata addresses (169.254.169.254/32, fd00:ec2::254/128 on
#     AWS; 169.254.42.42/32 on Scaleway, AXI-2979 review round 1).
#
# This script only ever renders or queries rules; it NEVER touches this
# machine's real network namespace unless `--apply` is passed explicitly —
# see CLAUDE.md's standing test-run rule (apply only in a container/netns).
#
# Usage:
#   nftables-allowlist.sh render  <dest1[:port1]> [dest2[:port2] ...]   # print ruleset, no side effect
#   nftables-allowlist.sh apply   <dest1[:port1]> [dest2[:port2] ...]   # apply via `nft -f -` (needs CAP_NET_ADMIN)
#   nftables-allowlist.sh check                                        # print ACTIVE / INACTIVE on stdout
set -euo pipefail

TABLE="axiome_worker_egress"
METADATA_V4="169.254.169.254/32"
METADATA_V6="fd00:ec2::254/128"
# Scaleway's instance-metadata endpoint (AXI-2979 review round 1) — no
# documented IPv6 equivalent, so only the v4 address is dropped.
METADATA_SCALEWAY_V4="169.254.42.42/32"

usage() { sed -n '2,20p' "$0"; exit 1; }

render_ruleset() {
  local dests=("$@")
  printf 'table inet %s {\n' "${TABLE}"
  printf '  chain input {\n    type filter hook input priority 0; policy drop;\n'
  printf '    ct state established,related accept\n    iif "lo" accept\n  }\n'
  printf '  chain output {\n    type filter hook output priority 0; policy drop;\n'
  printf '    ct state established,related accept\n    oif "lo" accept\n'
  printf '    ip daddr %s drop\n    ip6 daddr %s drop\n' "${METADATA_V4}" "${METADATA_V6}"
  printf '    ip daddr %s drop\n' "${METADATA_SCALEWAY_V4}"
  printf '    udp dport 53 accept\n    tcp dport 53 accept\n'
  for dest in "${dests[@]}"; do
    render_destination_rule "${dest}"
  done
  printf '  }\n}\n'
}

render_destination_rule() {
  local dest="$1" host="${1%%:*}" port=""
  [[ "${dest}" == *:* ]] && port="${dest##*:}"
  if [[ -n "${port}" ]]; then
    printf '    ip daddr %s tcp dport %s accept\n' "${host}" "${port}"
  else
    printf '    ip daddr %s accept\n' "${host}"
  fi
}

cmd_check() {
  if nft list table inet "${TABLE}" >/dev/null 2>&1; then
    echo "ACTIVE"
  else
    echo "INACTIVE"
    return 1
  fi
}

main() {
  [[ $# -ge 1 ]] || usage
  local action="$1"; shift
  case "${action}" in
    render) render_ruleset "$@" ;;
    apply)  render_ruleset "$@" | nft -f - ;;
    check)  cmd_check ;;
    *)      usage ;;
  esac
}

main "$@"
