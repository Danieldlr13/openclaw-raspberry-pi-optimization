#!/usr/bin/env bash
# Summarize the LAST gateway start from the systemd journal. Read-only: it starts and changes nothing.
# Run it before and after the optimization to compare, with the same unit.
#
#   startup-report.sh <unit> [--user]
#   startup-report.sh openclaw-gateway --user      # standard user unit
#   startup-report.sh my-gateway                   # system unit
#
# Shows: slowest phases, per-plugin load, milestones (HTTP and WhatsApp listening), CPU saturation warnings and,
# if the gateway is running, its memory and Node memory flags. Review the output before sharing it.
set -u
UNIT="${1:-}"
[ -n "$UNIT" ] || { echo "usage: $0 <unit> [--user]" >&2; exit 2; }
SCOPE=""; [ "${2:-}" = "--user" ] && SCOPE="--user"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp)"; trap 'rm -f "$TMP"' EXIT

# short-iso includes the year and time zone, which the milestone calculation needs.
# shellcheck disable=SC2086
if ! journalctl $SCOPE -u "$UNIT" -o short-iso --no-pager >"$TMP" 2>/dev/null || [ ! -s "$TMP" ]; then
  echo "Could not read the journal of unit '$UNIT'. Try with sudo, or with --user for a user unit." >&2
  exit 3
fi
node "$HERE/analyze-trace.mjs" "$TMP"

echo
echo "== Gateway process right now =="
PID="$(pgrep -o -f '^openclaw-gateway' 2>/dev/null || true)"
if [ -z "$PID" ]; then
  echo "  (no running 'openclaw-gateway' process found)"
else
  echo "  pid=$PID  RSS=$(( $(awk '/^VmRSS:/ {print $2}' "/proc/$PID/status" 2>/dev/null || echo 0) / 1024 )) MiB"
  echo "  Node memory flags in argv:"
  tr '\0' ' ' <"/proc/$PID/cmdline" 2>/dev/null | grep -o -E -- '--max[-_a-z]*=?[0-9a-z%]*' | sed 's/^/    /' || echo "    (none)"
  echo "  relevant variables (only these three; the full environment may contain keys):"
  if [ ! -r "/proc/$PID/environ" ]; then
    echo "    (cannot read: run with sudo to see them)"
  else
    for v in NODE_OPTIONS NODE_COMPILE_CACHE OPENCLAW_NO_RESPAWN; do
      val="$(tr '\0' '\n' <"/proc/$PID/environ" 2>/dev/null | grep -E "^$v=" | head -1)"
      echo "    ${val:-$v=<not set>}"
    done
  fi
fi
echo
echo "== System memory =="
free -m
