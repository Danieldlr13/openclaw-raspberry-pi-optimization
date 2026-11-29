#!/usr/bin/env bash
# Install the "lite" OpenClaw package on a Raspberry Pi, with backup and rollback.
#
# Run it as the SAME user that owns the OpenClaw install (the one with `openclaw` and its Node in PATH).
#
#   install.sh <package.tgz> [options]
#
# Options:
#   --dry-run          Run all checks and show what would happen. Changes nothing.
#   --service NAME     systemd unit that runs the gateway. Default: auto-detect the standard user unit
#                      `openclaw-gateway.service`; if it is not found you must pass --service or --no-service.
#   --system | --user  Scope of that unit (default with --service: --system, which uses sudo).
#   --start-cmd CMD    Command that starts the gateway again (for example 'my-launcher on'). REQUIRED when the
#                      unit is transient (created with systemd-run): it disappears when stopped, so
#                      `systemctl start` can no longer find it.
#   --no-service       Do not touch systemd. You stop the gateway before running this and start it afterwards.
#   --disable-ui       Also turn the Control UI (web dashboard) off. Off by default: it saves only ~20 MiB.
#
# Order of operations: checks -> backup -> stop gateway -> install package -> `openclaw doctor --fix` (removes the
# external plugin copies that would shadow the bundled ones) -> config patch -> systemd drop-in -> start -> verify.
# If a check fails before the stop, nothing has changed except (possibly) the backup directory.
set -u

TGZ=""; DRY=0; NOSVC=0; DISABLE_UI=0; UNIT=""; SCOPE="system"; STARTCMD=""; TRANSIENT=0
usage() { sed -n '2,/^set -u/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1;; --no-service) NOSVC=1;; --disable-ui) DISABLE_UI=1;;
    --service) UNIT="${2:-}"; shift;; --start-cmd) STARTCMD="${2:-}"; shift;;
    --system) SCOPE=system;; --user) SCOPE=user;;
    -h|--help) usage; exit 0;;
    -*) echo "unknown option: $1" >&2; exit 2;;
    *) TGZ="$1";;
  esac; shift
done
[ -n "$TGZ" ] && [ -f "$TGZ" ] || { echo "usage: $0 <package.tgz> [options]  (see --help)" >&2; exit 2; }
TGZ="$(readlink -f "$TGZ")"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE="${OPENCLAW_STATE_DIR:-$HOME/.openclaw}"
BK="${PI_LITE_BACKUPS:-$HOME/pi-lite-backups}/$(date +%Y%m%d-%H%M%S)"
PORT="${OPENCLAW_GATEWAY_PORT:-18789}"
DROPIN_NAME="pi-lite.conf"

say()  { echo "[install] $*"; }
fail() { echo "[install] ERROR: $*" >&2; exit 1; }
run()  { if [ "$DRY" = 1 ]; then echo "[dry-run] $*"; else eval "$@"; fi; }
ctl()  { if [ "$SCOPE" = system ]; then sudo systemctl "$@"; else systemctl --user "$@"; fi; }

# ---------- 1. Checks (nothing is changed) ----------
say "pre-flight checks"
command -v openclaw >/dev/null || fail "'openclaw' is not in PATH. Are you the user that owns the install?"
command -v node >/dev/null || fail "'node' is not in PATH"
command -v npm  >/dev/null || fail "'npm' is not in PATH"
NODE_V="$(node --version)"
case "$NODE_V" in v24.*|v26.*) ;; *) fail "Node $NODE_V is not supported by OpenClaw (needs 24.x or 26.x)";; esac

TGZ_LIST="$(tar -tzf "$TGZ" 2>/dev/null)" || fail "cannot read the .tgz (incomplete download?)"
PKG_VERSION="$(tar -xOzf "$TGZ" package/package.json 2>/dev/null | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{console.log(JSON.parse(s).version)}catch{process.exit(1)}})')" \
  || fail "cannot read the package version from the .tgz"
CUR="$(openclaw --version 2>&1 | head -1)"
CUR_VERSION="$(grep -o -E '[0-9]{4}\.[0-9]+\.[0-9]+' <<<"$CUR" | head -1)"
say "installed: $CUR | package: $PKG_VERSION | node $NODE_V | $(uname -m)"
[ "$CUR_VERSION" = "$PKG_VERSION" ] || fail "installed OpenClaw is '$CUR_VERSION' but the package is '$PKG_VERSION'. This tool only swaps a package for the SAME version (it never upgrades or downgrades). Nothing changed."
[ "$(uname -m)" = aarch64 ] || say "WARNING: architecture is not aarch64; this was only tested on ARM64"
for id in whatsapp amazon-bedrock codex duckduckgo; do
  grep -q "^package/dist/extensions/$id/openclaw.plugin.json$" <<<"$TGZ_LIST" || fail "the package does not include the '$id' plugin"
done
say "the package bundles the 4 plugins"

[ -d "$STATE" ] || fail "state directory $STATE does not exist"
# Permissions: if any of this failed AFTER stopping the gateway, the assistant would be left down.
NPM_LIB="$(npm prefix -g 2>/dev/null)/lib/node_modules"
{ [ -d "$NPM_LIB" ] && [ -w "$NPM_LIB" ]; } || fail "user '$(id -un)' cannot write to $NPM_LIB (where the openclaw package lives). Run this as the user that owns it. Nothing changed."
[ -w "$STATE" ] || fail "user '$(id -un)' cannot write to the state directory $STATE. Nothing changed."
CONFIG_PATH="$(openclaw config file 2>/dev/null | tail -1)"
{ [ -n "$CONFIG_PATH" ] && [ -w "$CONFIG_PATH" ]; } || fail "cannot write the config file ('$CONFIG_PATH'). Nothing changed."
openclaw config validate >/dev/null 2>&1 || fail "your current config does NOT validate (openclaw config validate). Fix it first; I will not install on top of a broken config."
FREE_MB=$(df -Pm "$HOME" | awk 'NR==2{print $4}'); [ "$FREE_MB" -ge 1500 ] || fail "low disk space in $HOME: ${FREE_MB} MiB (about 1500 needed)"

if [ "$NOSVC" = 0 ]; then
  if [ -z "$UNIT" ]; then
    if systemctl --user cat openclaw-gateway.service >/dev/null 2>&1; then UNIT="openclaw-gateway"; SCOPE="user"; say "using the standard user unit openclaw-gateway.service"
    else fail "no unit selected and the standard user unit 'openclaw-gateway.service' was not found. Pass --service NAME [--system|--user] [--start-cmd CMD], or --no-service to manage the gateway yourself. Nothing changed."; fi
  fi
  { [ "$DRY" = 1 ] || [ "$SCOPE" = user ] || sudo -n true 2>/dev/null; } || fail "'sudo' asks for a password or is unavailable for '$(id -un)'; it is needed to stop/start a system unit. Nothing changed."
  ctl cat "$UNIT" >/dev/null 2>&1 || fail "systemd unit '$UNIT' ($SCOPE scope) not found. Check --service/--system/--user, or use --no-service."
  if ctl cat "$UNIT" 2>/dev/null | head -1 | grep -q "/run/systemd/transient/"; then
    TRANSIENT=1; say "unit '$UNIT' is TRANSIENT (created with systemd-run): it disappears when stopped"
    [ -n "$STARTCMD" ] || fail "because the unit is transient you must say how to start it again: --start-cmd 'COMMAND'. Nothing changed."
  fi
  if [ -n "$STARTCMD" ] && ! command -v "${STARTCMD%% *}" >/dev/null 2>&1; then fail "start command '${STARTCMD%% *}' is not in this user's PATH. Nothing changed."; fi
else
  if [ "$DRY" = 0 ] && [ "$(curl -s -o /dev/null -m 2 -w '%{http_code}' "http://127.0.0.1:$PORT/healthz")" = 200 ]; then
    fail "--no-service was given but a gateway is answering on port $PORT. Stop it first (files must not be replaced under a running gateway). Nothing changed."
  fi
fi
[ "$DRY" = 1 ] && say "DRY RUN: nothing will be modified"
if [ "$DRY" = 1 ]; then SCRATCH="$(mktemp -d)"; else SCRATCH=""; fi

# ---------- 2. Backup ----------
say "backup in $BK"
run "mkdir -p '$BK'"
run "cp -p '$CONFIG_PATH' '$BK/openclaw.json'"
[ -d "$STATE/credentials" ] && run "tar -czf '$BK/credentials.tgz' -C '$STATE' credentials"
run "echo '$CUR' > '$BK/version-before.txt'"
run "npm ls -g --depth=0 --json > '$BK/npm-global-before.json' 2>/dev/null || true"
run "printf 'version=%s\nunit=%s\nscope=%s\nstate=%s\nconfig=%s\ntgz=%s\n' '$CUR_VERSION' '$UNIT' '$SCOPE' '$STATE' '$CONFIG_PATH' '$TGZ' > '$BK/info.txt'"
if [ "$NOSVC" = 0 ]; then
  run "{ ctl cat '$UNIT' 2>/dev/null | grep -v -i -E 'token|secret|key|password' ; } > '$BK/unit-before.txt' || true"
fi

# ---------- 3. Stop the gateway ----------
if [ "$NOSVC" = 0 ]; then
  say "stopping $UNIT (WhatsApp is offline until this finishes)"
  run "ctl stop '$UNIT'"
fi
# State copy taken while the gateway is stopped, so SQLite files are consistent.
run "tar -czf '$BK/state-minus-npm.tgz' -C '$STATE' --exclude='./npm' --exclude='./logs' --exclude='./tmp' . 2>/dev/null || true"

# ---------- 4. Install the package ----------
say "installing the package"
run "npm install -g '$TGZ' > '$BK/npm-install.log' 2>&1" || fail "npm install failed (see $BK/npm-install.log). Run: $HERE/rollback.sh '$BK'"
[ "$DRY" = 1 ] || say "installed version: $(openclaw --version 2>&1 | head -1)"

# ---------- 5. doctor: remove the external plugin copies ----------
say "openclaw doctor --fix (removes external copies that shadow the bundled plugins)"
run "openclaw doctor --fix --non-interactive > '$BK/doctor-fix.log' 2>&1" || say "WARNING: doctor exited with an error (see $BK/doctor-fix.log)"
[ "$DRY" = 1 ] || { grep -i -E "shadow|stale managed|Removed" "$BK/doctor-fix.log" | cut -c1-200 | head -8; }

# ---------- 6. Config patch ----------
PATCH="${SCRATCH:-$BK}/patch.json5"
{
  echo '{'
  echo '  "update": { "checkOnStart": false }'
  [ "$DISABLE_UI" = 1 ] && echo '  , "gateway": { "controlUi": { "enabled": false } }'
  echo '}'
} > "$PATCH" 2>/dev/null
say "config patch: $(tr -d '\n ' < "$PATCH")"
run "openclaw config patch --file '$PATCH' --dry-run >/dev/null" || fail "the config patch does not validate; not applying it"
run "openclaw config patch --file '$PATCH' >/dev/null"
run "openclaw config validate >/dev/null" || fail "the config is invalid after the patch. Run: $HERE/rollback.sh '$BK'"

# ---------- 7. systemd drop-in with the memory variables ----------
if [ "$NOSVC" = 0 ]; then
  EXIST_NODE_OPTS="$(ctl show "$UNIT" -p Environment --value 2>/dev/null | tr ' ' '\n' | sed -n 's/^NODE_OPTIONS=//p' | head -1)"
  case " $EXIST_NODE_OPTS " in *max-semi-space-size*) NODE_OPTS="$EXIST_NODE_OPTS";; *) NODE_OPTS="${EXIST_NODE_OPTS:+$EXIST_NODE_OPTS }--max-semi-space-size=4";; esac
  say "resulting NODE_OPTIONS: $NODE_OPTS"
  if [ "$SCOPE" = system ]; then DROPIN_DIR="/etc/systemd/system/$UNIT.service.d"; SUDO="sudo"; else DROPIN_DIR="$HOME/.config/systemd/user/$UNIT.service.d"; SUDO=""; fi
  DROPIN_TMP="${SCRATCH:-$BK}/$DROPIN_NAME"
  { echo "[Service]"; echo "Environment=OPENCLAW_NO_RESPAWN=1"; echo "Environment=MALLOC_ARENA_MAX=2"
    echo "Environment=NODE_OPTIONS=$NODE_OPTS"
    echo "Environment=NODE_COMPILE_CACHE=/var/tmp/openclaw-compile-cache"; } > "$DROPIN_TMP" 2>/dev/null
  run "mkdir -p /var/tmp/openclaw-compile-cache"
  run "$SUDO mkdir -p '$DROPIN_DIR' && $SUDO cp '$DROPIN_TMP' '$DROPIN_DIR/$DROPIN_NAME'"
  run "if [ '$SCOPE' = system ]; then sudo systemctl daemon-reload; else systemctl --user daemon-reload; fi"
fi

# ---------- 8. Start and verify ----------
if [ "$NOSVC" = 0 ]; then
  if [ -n "$STARTCMD" ]; then say "starting with: $STARTCMD"; run "$STARTCMD"; else say "starting $UNIT"; run "ctl start '$UNIT'"; fi
  say "waiting for /startupz (up to 20 min; the first start also builds the compile cache)"
  if [ "$DRY" = 0 ]; then
    OK=""; T0=$SECONDS
    for _ in $(seq 1 1200); do
      [ "$(curl -s -o /dev/null -m 2 -w '%{http_code}' "http://127.0.0.1:$PORT/startupz")" = 200 ] && { OK=$((SECONDS-T0)); break; }
      sleep 1
    done
    [ -n "$OK" ] && say "gateway ready in ${OK}s" || fail "the gateway did not answer within 20 min. Check: journalctl -u $UNIT. To go back: $HERE/rollback.sh '$BK'"
    MPID="$(ctl show "$UNIT" -p MainPID --value 2>/dev/null)"
    if [ -n "$MPID" ] && [ "$MPID" != 0 ] && [ -r "/proc/$MPID/environ" ]; then
      if tr '\0' '\n' < "/proc/$MPID/environ" 2>/dev/null | grep -q '^MALLOC_ARENA_MAX=2$'; then say "the memory variables reached the process"
      else say "WARNING: the drop-in variables did NOT reach the process. Add to your systemd-run command: --setenv=MALLOC_ARENA_MAX=2 --setenv=NODE_OPTIONS='$NODE_OPTS' --setenv=OPENCLAW_NO_RESPAWN=1 --setenv=NODE_COMPILE_CACHE=/var/tmp/openclaw-compile-cache (see scripts/patch-launcher.sh)"; fi
    else say "could not read the process environment ($MPID) to verify the variables (sudo may be needed)"; fi
    say "/readyz: $(curl -s -o /dev/null -m 3 -w '%{http_code}' "http://127.0.0.1:$PORT/readyz") (200 = channels ready; 503 can be normal for a few seconds)"
  fi
fi

[ -n "$SCRATCH" ] && rm -rf "$SCRATCH"
if [ "$DRY" = 1 ]; then
  say "DRY RUN FINISHED: nothing was changed. Remove --dry-run to install for real."
else
  say "DONE. Backup: $BK"
  say "To go back:  $HERE/rollback.sh '$BK'${UNIT:+ --service $UNIT --$SCOPE}${STARTCMD:+ --start-cmd '$STARTCMD'}"
  say "Now send a real WhatsApp message and check that the assistant answers."
fi
