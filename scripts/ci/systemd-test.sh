#!/usr/bin/env bash
# CI test of the installer against REAL systemd units (needs systemd and passwordless sudo):
#   phase 1  transient unit created with systemd-run (needs --start-cmd)
#   phase 2  ordinary persistent system unit (installer starts it with systemctl)
#   phase 3  standard user unit (systemctl --user); SKIPPED, not failed, if the runner has no user bus
# Each phase: official package + external plugins -> install.sh -> checks -> rollback.sh.
# Credentials are SIMULATED. Usage: systemd-test.sh <lite.tgz> <output-dir>
set -u
LITE="$(readlink -f "$1")"; OUT="$2"; mkdir -p "$OUT"; OUT="$(readlink -f "$OUT")"
ME="$(id -un)"; REAL_HOME="$HOME"
HERE="$(cd "$(dirname "$0")" && pwd)"; SCRIPTS="$HERE/.."
export HOME="$OUT/home"; mkdir -p "$HOME"; export OPENCLAW_STATE_DIR="$HOME/.openclaw"
export NPM_CONFIG_PREFIX="$OUT/prefix"; export PATH="$NPM_CONFIG_PREFIX/bin:$PATH"
FAIL=0; LOG="$OUT/test.log"; PORT=18789; SKIPPED=0
VERSION="$(tar -xOzf "$LITE" package/package.json | node -p 'JSON.parse(require("fs").readFileSync(0,"utf8")).version')"
say()   { echo "[systemd-test] $*" | tee -a "$LOG"; }
check() { if eval "$2"; then say "  OK    $1"; else say "  FAIL  $1"; FAIL=$((FAIL+1)); fi; }
tailonfail() { if [ "$1" != 0 ]; then say "--- last lines of $2:"; tail -25 "$2" | sed "s/^/    /" | tee -a "$LOG"; fi; }
waitready() { for _ in $(seq 1 300); do [ "$(curl -s -o /dev/null -m 2 -w '%{http_code}' http://127.0.0.1:$PORT/startupz)" = 200 ] && return 0; sleep 1; done; return 1; }
LITE_FILE="$NPM_CONFIG_PREFIX/lib/node_modules/openclaw/dist/extensions/whatsapp/openclaw.plugin.json"
export PI_LITE_BACKUPS="$OUT/backups"

say "systemd: $(systemctl --version | head -1) | user: $ME | passwordless sudo: $(sudo -n true 2>/dev/null && echo yes || echo NO)"
say "== setup: official $VERSION + 4 external plugins =="
npm install -g "openclaw@$VERSION" >"$OUT/official.log" 2>&1 || { say "FAIL installing the official package"; exit 10; }
mkdir -p "$OPENCLAW_STATE_DIR/credentials/whatsapp/default"; echo '{"fake":1}' > "$OPENCLAW_STATE_DIR/credentials/whatsapp/default/creds.json"
cat >"$OPENCLAW_STATE_DIR/openclaw.json" <<'JSON'
{ "gateway": { "mode": "local", "bind": "loopback", "port": 18789, "auth": { "mode": "token", "token": "ci-systemd-token" } },
  "channels": { "whatsapp": { "enabled": true } },
  "plugins": { "entries": { "whatsapp": { "enabled": true }, "duckduckgo": { "enabled": true }, "codex": { "enabled": true },
    "amazon-bedrock": { "enabled": true, "config": { "discovery": { "enabled": false } } } } } }
JSON
for p in whatsapp amazon-bedrock-provider codex duckduckgo-plugin; do openclaw plugins install "npm:@openclaw/$p@$VERSION" --acknowledge-install-policy-warning >>"$OUT/ext.log" 2>&1; done

# Common checks after an install. $1 = unit name, $2 = scope flag (--system|--user), $3 = old pid
after_install_checks() {
  local unit="$1" scope="$2" oldpid="$3" newpid envtxt cmd
  [ "$scope" = "--user" ] && cmd="systemctl --user" || cmd="sudo systemctl"
  newpid="$($cmd show "$unit" -p MainPID --value)"
  check "gateway is running after the install" '$cmd is-active "$unit" >/dev/null 2>&1'
  check "it is a new process" '[ -n "$newpid" ] && [ "$newpid" != 0 ] && [ "$newpid" != "$oldpid" ]'
  check "the lite package is installed (whatsapp inside dist)" '[ -f "$LITE_FILE" ]'
  envtxt="$(sudo cat "/proc/$newpid/environ" 2>/dev/null | tr '\0' '\n' | grep -E '^(MALLOC_ARENA_MAX|NODE_OPTIONS|OPENCLAW_NO_RESPAWN|NODE_COMPILE_CACHE)=')"
  echo "$envtxt" | sed 's/^/      /' | tee -a "$LOG"
  check "MALLOC_ARENA_MAX=2 reached the process" 'grep -q "^MALLOC_ARENA_MAX=2$" <<<"$envtxt"'
  check "NODE_OPTIONS with semi-space reached the process" 'grep -q "max-semi-space-size=4" <<<"$envtxt"'
  check "gateway answers /startupz" 'waitready'
}

# ---------------- phase 1: transient unit (systemd-run) ----------------
UNIT=oc-transient
say "== PHASE 1: transient unit (systemd-run) =="
LAUNCH="$OUT/launcher"
cat >"$LAUNCH" <<LEOF
#!/usr/bin/env bash
case "\$1" in
  on)  sudo systemd-run --unit=$UNIT --uid=$ME --gid=$(id -gn) --property=WorkingDirectory=$HOME \\
         --setenv=PATH=$PATH --setenv=HOME=$HOME --setenv=OPENCLAW_STATE_DIR=$OPENCLAW_STATE_DIR \\
         $NPM_CONFIG_PREFIX/bin/openclaw gateway ;;
  off) sudo systemctl stop $UNIT ;;
esac
LEOF
chmod +x "$LAUNCH"
bash "$LAUNCH" on >"$OUT/p1-on.log" 2>&1
check "[p1] gateway starts as a transient unit" 'waitready'
check "[p1] the unit is transient" 'systemctl cat $UNIT 2>/dev/null | head -1 | grep -q /run/systemd/transient/'
OLD="$(systemctl show $UNIT -p MainPID --value)"
bash "$SCRIPTS/install.sh" "$LITE" --service $UNIT --system >"$OUT/p1-nostart.log" 2>&1; RC=$?
check "[p1] without --start-cmd the installer refuses" '[ "$RC" != 0 ]'
check "[p1] ...and the official gateway keeps running (it was not stopped)" '[ "$(systemctl show $UNIT -p MainPID --value)" = "$OLD" ]'
bash "$SCRIPTS/install.sh" "$LITE" --service $UNIT --system --start-cmd "bash $LAUNCH on" --disable-ui >"$OUT/p1-install.log" 2>&1; RC=$?; tailonfail "$RC" "$OUT/p1-install.log"
check "[p1] install.sh finished OK" '[ "$RC" = 0 ]'
after_install_checks $UNIT --system "$OLD"
check "[p1] Control UI disabled (GET / = 404)" '[ "$(curl -s -o /dev/null -m 3 -w "%{http_code}" http://127.0.0.1:$PORT/)" = 404 ]'
BK1="$(ls -d "$PI_LITE_BACKUPS"/* | tail -1)"
bash "$SCRIPTS/rollback.sh" "$BK1" --start-cmd "bash $LAUNCH on" >"$OUT/p1-rollback.log" 2>&1; RC=$?; tailonfail "$RC" "$OUT/p1-rollback.log"
check "[p1] rollback finished OK" '[ "$RC" = 0 ]'
check "[p1] official gateway is active again" 'waitready'
check "[p1] the official package is back" '[ ! -f "$LITE_FILE" ]'
check "[p1] the lite drop-in was removed" '[ ! -f /etc/systemd/system/$UNIT.service.d/pi-lite.conf ]'
bash "$LAUNCH" off >/dev/null 2>&1; sleep 2

# ---------------- phase 2: ordinary persistent system unit ----------------
UNIT=oc-persist
say "== PHASE 2: persistent system unit =="
sudo tee /etc/systemd/system/$UNIT.service >/dev/null <<UEOF
[Unit]
Description=OpenClaw test gateway
[Service]
User=$ME
WorkingDirectory=$HOME
Environment=PATH=$PATH
Environment=HOME=$HOME
Environment=OPENCLAW_STATE_DIR=$OPENCLAW_STATE_DIR
ExecStart=$NPM_CONFIG_PREFIX/bin/openclaw gateway
UEOF
sudo systemctl daemon-reload; sudo systemctl start $UNIT
check "[p2] persistent unit starts" 'waitready'
OLD="$(systemctl show $UNIT -p MainPID --value)"
bash "$SCRIPTS/install.sh" "$LITE" --service $UNIT --system >"$OUT/p2-install.log" 2>&1; RC=$?; tailonfail "$RC" "$OUT/p2-install.log"
check "[p2] install.sh finished OK (no --start-cmd needed)" '[ "$RC" = 0 ]'
after_install_checks $UNIT --system "$OLD"
BK2="$(ls -d "$PI_LITE_BACKUPS"/* | tail -1)"
bash "$SCRIPTS/rollback.sh" "$BK2" >"$OUT/p2-rollback.log" 2>&1; RC=$?; tailonfail "$RC" "$OUT/p2-rollback.log"
check "[p2] rollback finished OK" '[ "$RC" = 0 ]'
check "[p2] official gateway is active again" 'waitready'
check "[p2] the official package is back" '[ ! -f "$LITE_FILE" ]'
sudo systemctl stop $UNIT; sudo rm -f /etc/systemd/system/$UNIT.service; sudo systemctl daemon-reload; sleep 2

# ---------------- phase 3: standard user unit ----------------
UNIT=openclaw-gateway
say "== PHASE 3: standard user unit (systemctl --user) =="
sudo loginctl enable-linger "$ME" 2>/dev/null; sleep 3
export XDG_RUNTIME_DIR="/run/user/$(id -u)"; export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
if ! systemctl --user daemon-reload >"$OUT/p3-bus.log" 2>&1; then
  say "  SKIPPED: this runner has no usable systemd user session ($(head -1 "$OUT/p3-bus.log"))"; SKIPPED=1
else
  mkdir -p "$REAL_HOME/.config/systemd/user"
  cat >"$REAL_HOME/.config/systemd/user/$UNIT.service" <<UEOF
[Service]
WorkingDirectory=$HOME
Environment=PATH=$PATH
Environment=HOME=$HOME
Environment=OPENCLAW_STATE_DIR=$OPENCLAW_STATE_DIR
ExecStart=$NPM_CONFIG_PREFIX/bin/openclaw gateway
UEOF
  systemctl --user daemon-reload; systemctl --user start $UNIT
  check "[p3] user unit starts" 'waitready'
  OLD="$(systemctl --user show $UNIT -p MainPID --value)"
  # The installer finds the standard user unit by itself (no --service needed). HOME must be the real one so the
  # drop-in lands where the user manager looks for it; the state dir is passed through OPENCLAW_STATE_DIR.
  HOME="$REAL_HOME" bash "$SCRIPTS/install.sh" "$LITE" >"$OUT/p3-install.log" 2>&1; RC=$?; tailonfail "$RC" "$OUT/p3-install.log"
  check "[p3] install.sh finished OK with auto-detected unit" '[ "$RC" = 0 ] && grep -q "standard user unit" "$OUT/p3-install.log"'
  after_install_checks $UNIT --user "$OLD"
  BK3="$(ls -d "$PI_LITE_BACKUPS"/* 2>/dev/null | tail -1)"; say "  phase 3 backup: ${BK3:-<NOT FOUND>}"
  HOME="$REAL_HOME" bash "$SCRIPTS/rollback.sh" "$BK3" >"$OUT/p3-rollback.log" 2>&1; RC=$?; tailonfail "$RC" "$OUT/p3-rollback.log"
  check "[p3] rollback finished OK" '[ "$RC" = 0 ]'
  check "[p3] official gateway is active again" 'waitready'
  check "[p3] the official package is back" '[ ! -f "$LITE_FILE" ]'
  systemctl --user stop $UNIT; rm -f "$REAL_HOME/.config/systemd/user/$UNIT.service"; systemctl --user daemon-reload
fi

say "== RESULT: $FAIL failed checks$([ "$SKIPPED" = 1 ] && echo ' (phase 3 SKIPPED: no user session on this runner)') =="
exit $FAIL
