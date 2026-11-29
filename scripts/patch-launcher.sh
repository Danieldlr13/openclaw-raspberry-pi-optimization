#!/usr/bin/env bash
# OPTIONAL. Only needed if the systemd drop-in written by install.sh does NOT reach your gateway process
# (install.sh tells you so when it verifies the environment).
#
# Adds environment variables to a script that starts the gateway with `systemd-run`, by inserting
# `--setenv=VAR=value \` lines right after the line that contains `systemd-run`. It makes a backup first,
# refuses to touch anything it does not fully understand, and never rewrites the rest of your script.
#
#   patch-launcher.sh <script> [--dry-run]           add the four variables used by this project
#   patch-launcher.sh <script> --restore <backup>    restore a backup
set -u
SCRIPT="${1:-}"; shift || true
DRY=0; RESTORE=""
while [ $# -gt 0 ]; do case "$1" in --dry-run) DRY=1;; --restore) RESTORE="${2:-}"; shift;; *) echo "unknown option: $1" >&2; exit 2;; esac; shift; done
[ -f "$SCRIPT" ] || { echo "usage: $0 <script> [--dry-run | --restore <backup>]" >&2; exit 2; }
if [ -n "$RESTORE" ]; then sudo cp -p "$RESTORE" "$SCRIPT" && echo "restored $SCRIPT from $RESTORE"; exit $?; fi

VARS=( "OPENCLAW_NO_RESPAWN=1" "MALLOC_ARENA_MAX=2" "NODE_OPTIONS=--max-semi-space-size=4" "NODE_COMPILE_CACHE=/var/tmp/openclaw-compile-cache" )
N=$(grep -c 'systemd-run' "$SCRIPT"); [ "$N" = 1 ] || { echo "ERROR: expected exactly 1 line containing 'systemd-run' and found $N. Nothing changed." >&2; exit 1; }
LINE=$(grep -n 'systemd-run' "$SCRIPT" | cut -d: -f1)
# The systemd-run line must end with a backslash: the command continues on the next lines.
sed -n "${LINE}p" "$SCRIPT" | grep -q '\\[[:space:]]*$' || { echo "ERROR: line $LINE does not end in '\\'; unexpected format. Nothing changed." >&2; exit 1; }
if grep -q -- 'NODE_OPTIONS=' "$SCRIPT"; then echo "WARNING: the script already defines NODE_OPTIONS; review it by hand, I will not duplicate it." >&2; VARS=( "${VARS[@]/NODE_OPTIONS=*/}" ); fi

TMP="$(mktemp)"; ADDF="$(mktemp)"; NADD=0
for v in "${VARS[@]}"; do
  [ -z "$v" ] && continue; name="${v%%=*}"
  grep -q -- "--setenv=$name=" "$SCRIPT" && { echo "already present: $name"; continue; }
  printf '  --setenv=%s \\\n' "$v" >> "$ADDF"; NADD=$((NADD+1))
done
[ "$NADD" -gt 0 ] || { echo "nothing to add"; rm -f "$TMP" "$ADDF"; exit 0; }
# New lines are read from a file (awk -v corrupts newlines and backslashes).
awk -v n="$LINE" -v f="$ADDF" '{ print } NR==n { while ((getline l < f) > 0) print l }' "$SCRIPT" > "$TMP"
rm -f "$ADDF"
# STRUCTURAL verification (bash -n only checks syntax and would miss a malformed patch):
bash -n "$TMP" || { echo "ERROR: the resulting script has invalid syntax. Not applying." >&2; rm -f "$TMP"; exit 1; }
[ "$(wc -l < "$TMP")" -eq $(( $(wc -l < "$SCRIPT") + NADD )) ] || { echo "ERROR: line count mismatch. Not applying." >&2; rm -f "$TMP"; exit 1; }
[ "$(diff "$SCRIPT" "$TMP" | grep -c '^<')" = 0 ] || { echo "ERROR: the patch would modify existing lines (it must only add). Not applying." >&2; rm -f "$TMP"; exit 1; }
[ "$(diff "$SCRIPT" "$TMP" | grep '^>' | grep -vc '^> *--setenv=[A-Za-z_]*=.* \\$')" = 0 ] || { echo "ERROR: an added line does not have the expected format. Not applying." >&2; rm -f "$TMP"; exit 1; }
echo "--- proposed change ---"; diff -u "$SCRIPT" "$TMP" | sed 's/^/  /'
[ "$DRY" = 1 ] && { echo "(dry run: nothing was changed)"; rm -f "$TMP"; exit 0; }
BK="$SCRIPT.bak-pi-lite-$(date +%Y%m%d-%H%M%S)"; sudo cp -p "$SCRIPT" "$BK" && sudo cp "$TMP" "$SCRIPT" && rm -f "$TMP"
echo "applied. Backup: $BK   |   To undo: $0 $SCRIPT --restore $BK"
