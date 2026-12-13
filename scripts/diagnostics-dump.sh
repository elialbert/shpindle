#!/usr/bin/env bash
# Purpose: print a user's uploaded diagnostics rows (0190: --kind report) from a shpindex server.
# Usage:   scripts/diagnostics-dump.sh <user> [--kind perf|log|crash|metrics|report] [--since 1h] [--limit N]
# Reads GET /v1/diagnostics with a read-scope token. Credentials are never hard-coded and never printed:
#   SHPINDEX_URL           server base URL (falls back to SHPINDEX_DEV_URL)
#   DIAG_TOKEN             token to use, else the per-user token from E2E_<A|B>_TOKEN when <user> matches E2E_<A|B>_USER
#   SHPINDEX_CREDENTIALS   env file to source first (default ~/.config/shpindex-dev/e2e-credentials.env if present)
# Operators with database access can use the shpindex repo's own scripts/diagnostics-dump.sh instead.
set -euo pipefail

user="${1:-}"; [[ -n "$user" && "$user" != --* ]] || { sed -n 2,7p "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
shift
kind="" since="" limit="200"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --kind) kind="${2:?--kind needs a value}"; shift 2 ;;
    --since) since="${2:?--since needs a value}"; shift 2 ;;
    --limit) limit="${2:?--limit needs a value}"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 64 ;;
  esac
done

creds="${SHPINDEX_CREDENTIALS:-$HOME/.config/shpindex-dev/e2e-credentials.env}"
# The file only fills in what the caller left unset: a caller's URL/token always wins.
caller_url="${SHPINDEX_URL:-}" caller_token="${DIAG_TOKEN:-}"
if [[ -f "$creds" ]]; then set -a; . "$creds"; set +a; fi
[[ -z "$caller_url" ]] || SHPINDEX_URL="$caller_url"
[[ -z "$caller_token" ]] || DIAG_TOKEN="$caller_token"

base="${SHPINDEX_URL:-${SHPINDEX_DEV_URL:-}}"
[[ -n "$base" ]] || { echo "SHPINDEX_URL (or SHPINDEX_DEV_URL) is not set" >&2; exit 78; }

token="${DIAG_TOKEN:-}"
if [[ -z "$token" ]]; then
  if [[ "$user" == "${E2E_A_USER:-}" ]]; then token="${E2E_A_TOKEN:-}"
  elif [[ "$user" == "${E2E_B_USER:-}" ]]; then token="${E2E_B_TOKEN:-}"; fi
fi
[[ -n "$token" ]] || { echo "no token for '$user': set DIAG_TOKEN" >&2; exit 78; }

args=(--silent --show-error --fail-with-body --get "${base%/}/v1/diagnostics" --data-urlencode "limit=$limit")
[[ -n "$kind" ]] && args+=(--data-urlencode "kind=$kind")
[[ -n "$since" ]] && args+=(--data-urlencode "since=$since")

# The bearer goes through a curl config on stdin so it never shows up in the process list.
printf 'header = "Authorization: Bearer %s"\n' "$token" | curl --config - "${args[@]}"
echo
