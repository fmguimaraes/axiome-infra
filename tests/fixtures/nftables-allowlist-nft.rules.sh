# shellcheck shell=bash
# Fixture for the nft stub — AXI-2965 scripts/external-exec/nftables-allowlist.sh
# `check` subcommand. NFT_FIXTURE_LIST_TABLE_RC controls whether
# `nft list table inet axiome_worker_egress` reports the table as present.
stub_respond() {
  case "$1" in
    *"list table inet axiome_worker_egress"*) return "${NFT_FIXTURE_LIST_TABLE_RC:-0}" ;;
    *) return 99 ;;
  esac
}
