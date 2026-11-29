#!/usr/bin/env bash
# Go back to the official OpenClaw package and restore the config and credentials from a backup made by install.sh.
#
#   rollback.sh <backup-dir> [options]
#
# Options:
#   --service NAME     systemd unit that runs the gateway (default: read from the backup).
#   --system | --user  Scope of that unit (default: read from the backup).
#   --start-cmd CMD    How to start the gateway again (required if the unit is transient).
#   --no-service       Do not touch systemd.
#   --restore-state    Also restore the whole state (sessions, SQLite databases). Only if the state got damaged:
#                      it loses everything that happened since the backup.
#
# It reinstalls the official package of the SAME version recorded in the backup, restores openclaw.json and the
# credentials, removes the systemd drop-in, and reinstalls the four plugins as external packages (as the official
# package expects). Startup will be slow again (about the same as before the optimization).
set -u
BK=""; UNIT=""; SCOPE=""; NOSVC=0; RSTATE=0; STARTCMD=""
usage() { sed -n '2,/^set -u/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }
while [ $# -gt 0 ]; do
  case "$1" in
    --service) UNIT="${2:-}"; shift;; --start-cmd) STARTCMD="${2:-}"; shift;;
    --system) SCOPE=system;; --user) SCOPE=user;;
    --no-service) NOSVC=1;; --restore-state) RSTATE=1;;
    -h|--help) usage; exit 0;;
    -*) echo "unknown option: $1" >&2; exit 2;; *) BK="$1";;
  esac; shift
done
[ -d "$BK" ] || { echo "usage: $0 <backup-dir> [options]  (see --help)" >&2; exit 2; }
[ -f "$BK/openclaw.json" ] || { echo "the backup has no openclaw.json: $BK" >&2; exit 1; }
info() { grep -m1 "^$1=" "$BK/info.txt" 2>/dev/null | cut -d= -f2-; }
VERSION="$(info version)"
[ -n "$VERSION" ] || VERSION="$(grep -o -E '[0-9]{4}\.[0-9]+\.[0-9]+' "$BK/version-before.txt" 2>/dev/null | head -1)"
[ -n "$VERSION" ] || { echo "cannot determine the OpenClaw version to restore from $BK" >&2; exit 1; }
[ -n "$UNIT" ] || UNIT="$(info unit)"; [ -n "$SCOPE" ] || SCOPE="$(info scope)"; SCOPE="${SCOPE:-system}"
STATE="$(info state)"; STATE="${STATE:-${OPENCLAW_STATE_DIR:-$HOME/.openclaw}}"
CONFIG_PATH="$(info config)"; CONFIG_PATH="${CONFIG_PATH:-$STATE/openclaw.json}"
[ -n "$UNIT" ] || NOSVC=1
DROPIN_NAME="pi-lite.conf"
say() { echo "[rollback] $*"; }
ctl() { if [ "$SCOPE" = system ]; then sudo systemctl "$@"; else systemctl --user "$@"; fi; }

[ "$NOSVC" = 0 ] && { say "stopping $UNIT"; ctl stop "$UNIT"; }

say "reinstalling the official package openclaw@$VERSION"
npm install -g "openclaw@$VERSION" > "$BK/rollback-npm.log" 2>&1 || { echo "npm install failed (see $BK/rollback-npm.log)" >&2; exit 1; }
say "version: $(openclaw --version 2>&1 | head -1)"

say "restoring config -> $CONFIG_PATH"; cp -p "$BK/openclaw.json" "$CONFIG_PATH"
if [ -f "$BK/credentials.tgz" ]; then say "restoring credentials"; tar -xzf "$BK/credentials.tgz" -C "$STATE"; fi
if [ "$RSTATE" = 1 ] && [ -f "$BK/state-minus-npm.tgz" ]; then say "restoring the whole state"; tar -xzf "$BK/state-minus-npm.tgz" -C "$STATE"; fi

# Remove the drop-in so the unit is left as it was.
if [ "$NOSVC" = 0 ]; then
  if [ "$SCOPE" = system ]; then F="/etc/systemd/system/$UNIT.service.d/$DROPIN_NAME"; [ -f "$F" ] && sudo rm -f "$F" && sudo systemctl daemon-reload
  else F="$HOME/.config/systemd/user/$UNIT.service.d/$DROPIN_NAME"; [ -f "$F" ] && rm -f "$F" && systemctl --user daemon-reload; fi
fi

say "reinstalling the four plugins as external packages (the official package does not bundle them)"
for p in whatsapp amazon-bedrock-provider codex duckduckgo-plugin; do
  openclaw plugins install "npm:@openclaw/$p@$VERSION" --acknowledge-install-policy-warning >> "$BK/rollback-plugins.log" 2>&1 \
    && say "  ok @openclaw/$p" || say "  WARNING: could not reinstall @openclaw/$p (see $BK/rollback-plugins.log)"
done
openclaw config validate >/dev/null 2>&1 && say "config is valid" || say "WARNING: the config does not validate"
if [ "$NOSVC" = 0 ]; then
  if [ -n "$STARTCMD" ]; then say "starting with: $STARTCMD"; eval "$STARTCMD"; else say "starting $UNIT"; ctl start "$UNIT"; fi
fi
say "DONE. Startup will be slow again: the external plugins are prepared again on every start."
