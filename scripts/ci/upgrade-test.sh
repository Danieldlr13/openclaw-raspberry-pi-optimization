#!/usr/bin/env bash
# CI test of the real upgrade path, without systemd:
#   official package + 4 external plugins  ->  install.sh  ->  start  ->  rollback.sh
# Credentials and WhatsApp config are SIMULATED: the test only proves that no step deletes or changes them.
# Usage: upgrade-test.sh <lite.tgz> <output-dir>
set -u
LITE="$(readlink -f "$1")"; OUT="$2"; mkdir -p "$OUT"; OUT="$(readlink -f "$OUT")"
HERE="$(cd "$(dirname "$0")" && pwd)"; SCRIPTS="$HERE/.."
export HOME="$OUT/home"; mkdir -p "$HOME"; export OPENCLAW_STATE_DIR="$HOME/.openclaw"
export NPM_CONFIG_PREFIX="$OUT/prefix"; export PATH="$NPM_CONFIG_PREFIX/bin:$PATH"
FAIL=0; LOG="$OUT/test.log"; PORT=18789
VERSION="$(tar -xOzf "$LITE" package/package.json | node -p 'JSON.parse(require("fs").readFileSync(0,"utf8")).version')"
say()   { echo "[upgrade-test] $*" | tee -a "$LOG"; }
check() { if eval "$2"; then say "  OK    $1"; else say "  FAIL  $1"; FAIL=$((FAIL+1)); fi; }
hashdir() { (cd "$1" && find . -type f -exec sha256sum {} + 2>/dev/null | sort | sha256sum | cut -c1-16); }
cfgval()  { node -e 'const c=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const g=(o,p)=>p.split(".").reduce((a,k)=>a?.[k],o);console.log(JSON.stringify(g(c,process.argv[2])))' "$OPENCLAW_STATE_DIR/openclaw.json" "$1"; }
LITE_FILE="$NPM_CONFIG_PREFIX/lib/node_modules/openclaw/dist/extensions/whatsapp/openclaw.plugin.json"

say "== 1. Initial state: official package $VERSION with the 4 plugins as external packages (like the Pi) =="
npm install -g "openclaw@$VERSION" >"$OUT/official-install.log" 2>&1 || { say "FAIL installing the official package"; tail -20 "$OUT/official-install.log"; exit 10; }
say "version: $(openclaw --version 2>&1 | head -1)"
mkdir -p "$OPENCLAW_STATE_DIR/credentials/whatsapp/default"
echo '{"noiseKey":"fake","registrationId":4321}' > "$OPENCLAW_STATE_DIR/credentials/whatsapp/default/creds.json"
cat >"$OPENCLAW_STATE_DIR/openclaw.json" <<'JSON'
{ "gateway": { "mode": "local", "bind": "loopback", "auth": { "mode": "token", "token": "ci-upgrade-token" } },
  "channels": { "whatsapp": { "enabled": true } },
  "plugins": { "entries": { "whatsapp": { "enabled": true }, "duckduckgo": { "enabled": true }, "codex": { "enabled": true },
    "amazon-bedrock": { "enabled": true, "config": { "discovery": { "enabled": false } } } } } }
JSON
for p in whatsapp amazon-bedrock-provider codex duckduckgo-plugin; do
  openclaw plugins install "npm:@openclaw/$p@$VERSION" --acknowledge-install-policy-warning >>"$OUT/ext-install.log" 2>&1 && say "  external plugin ok: $p" || say "  FAIL external plugin: $p"
done
openclaw config validate >/dev/null 2>&1; say "initial config valid: exit=$?"
H_CFG0="$(sha256sum "$OPENCLAW_STATE_DIR/openclaw.json" | cut -c1-16)"; H_CRED0="$(hashdir "$OPENCLAW_STATE_DIR/credentials")"

say "== 2. --dry-run must change nothing =="
bash "$SCRIPTS/install.sh" "$LITE" --dry-run --no-service >"$OUT/dryrun.log" 2>&1; say "  exit=$?"
check "after dry-run the package is still the official one" '[ ! -f "$LITE_FILE" ]'
check "config untouched after dry-run" '[ "$(sha256sum "$OPENCLAW_STATE_DIR/openclaw.json" | cut -c1-16)" = "$H_CFG0" ]'
check "credentials untouched after dry-run" '[ "$(hashdir "$OPENCLAW_STATE_DIR/credentials")" = "$H_CRED0" ]'
check "dry-run says nothing was changed" 'grep -q "nothing was changed" "$OUT/dryrun.log"'

say "== 3. A different installed version must be refused =="
FAKE="$OUT/other-version.tgz"; mkdir -p "$OUT/fakepkg/package"; echo '{"name":"openclaw","version":"1999.1.1"}' > "$OUT/fakepkg/package/package.json"
tar -czf "$FAKE" -C "$OUT/fakepkg" package
bash "$SCRIPTS/install.sh" "$FAKE" --no-service >"$OUT/wrongversion.log" 2>&1; RC=$?
check "refused a package of another version (exit != 0)" '[ "$RC" != 0 ]'
check "still the official package after the refusal" '[ ! -f "$LITE_FILE" ]'

say "== 4. Real install (no systemd) =="
export PI_LITE_BACKUPS="$OUT/backups"
bash "$SCRIPTS/install.sh" "$LITE" --no-service --disable-ui >"$OUT/install.log" 2>&1; RC=$?; say "  exit=$RC"; tail -25 "$OUT/install.log" | sed 's/^/    /' | tee -a "$LOG"
BKDIR="$(ls -d "$PI_LITE_BACKUPS"/* 2>/dev/null | tail -1)"; say "backup: $BKDIR"
check "install.sh finished OK" '[ "$RC" = 0 ]'
check "installed version is $VERSION" '[[ "$(openclaw --version 2>&1)" == *"$VERSION"* ]]'
check "the 4 plugins are inside dist/extensions" 'for i in whatsapp amazon-bedrock codex duckduckgo; do [ -f "$NPM_CONFIG_PREFIX/lib/node_modules/openclaw/dist/extensions/$i/openclaw.plugin.json" ] || exit 1; done'
check "WhatsApp credentials are identical" '[ "$(hashdir "$OPENCLAW_STATE_DIR/credentials")" = "$H_CRED0" ]'
check "channels.whatsapp is still in the config" '[ "$(cfgval channels.whatsapp.enabled)" = true ]'
check "plugins.entries.whatsapp.enabled is still true" '[ "$(cfgval plugins.entries.whatsapp.enabled)" = true ]'
check "Control UI disabled (--disable-ui)" '[ "$(cfgval gateway.controlUi.enabled)" = false ]'
check "update.checkOnStart=false" '[ "$(cfgval update.checkOnStart)" = false ]'
check "the gateway token is preserved" '[ "$(cfgval gateway.auth.token)" = "\"ci-upgrade-token\"" ]'
check "backup has config, credentials, state and info" '[ -f "$BKDIR/openclaw.json" ] && [ -f "$BKDIR/credentials.tgz" ] && [ -f "$BKDIR/state-minus-npm.tgz" ] && grep -q "^version=$VERSION$" "$BKDIR/info.txt"'
check "config is valid" 'openclaw config validate >/dev/null 2>&1'

say "== 5. Start the installed package =="
OPENCLAW_GATEWAY_STARTUP_TRACE=1 OPENCLAW_NO_RESPAWN=1 MALLOC_ARENA_MAX=2 NODE_OPTIONS=--max-semi-space-size=4 openclaw gateway run --port $PORT >"$OUT/gateway.log" 2>&1 &
PID=$!; T0=$SECONDS; READY=""
for _ in $(seq 1 300); do kill -0 $PID 2>/dev/null || break; [ "$(curl -s -o /dev/null -m 2 -w '%{http_code}' http://127.0.0.1:$PORT/startupz)" = 200 ] && { READY=$((SECONDS-T0)); break; }; sleep 1; done
say "startupz 200 after ${READY:-NEVER}s"; sleep 20
say "RSS after 20 s idle: $(( $(awk '/^VmRSS:/{print $2}' /proc/$PID/status 2>/dev/null || echo 0) / 1024 )) MiB"
UIHTTP="$(curl -s -o /dev/null -m 3 -w '%{http_code}' http://127.0.0.1:$PORT/)"; say "GET / with the Control UI disabled: HTTP $UIHTTP"
kill -TERM $PID 2>/dev/null; sleep 4; kill -KILL $PID 2>/dev/null || true
grep -E "plugins\.gateway-load\.plugin\.(whatsapp|amazon-bedrock|codex|duckduckgo)" "$OUT/gateway.log" | sed -E 's/\x1b\[[0-9;]*m//g' | sed -E 's/.*plugin\.([a-z-]+) .*modulePreparationMs=([0-9.]+).*/    \1 modulePreparationMs=\2/' | tee -a "$LOG"
check "the gateway started" '[ -n "$READY" ]'
check "Control UI answers 404 when disabled" '[ "$UIHTTP" = 404 ]'
check "whatsapp module preparation < 100 ms" 'awk -v v="$(grep -E "plugin\.whatsapp " "$OUT/gateway.log" | sed -E "s/.*modulePreparationMs=([0-9.]+).*/\1/" | head -1)" "BEGIN{exit !(v!=\"\" && v<100)}"'

say "== 6. Rollback =="
bash "$SCRIPTS/rollback.sh" "$BKDIR" --no-service >"$OUT/rollback.log" 2>&1; RC=$?; say "  exit=$RC"; tail -12 "$OUT/rollback.log" | sed 's/^/    /' | tee -a "$LOG"
check "rollback finished OK" '[ "$RC" = 0 ]'
check "the official package is back (no whatsapp inside dist)" '[ ! -f "$LITE_FILE" ]'
check "config restored byte for byte" '[ "$(sha256sum "$OPENCLAW_STATE_DIR/openclaw.json" | cut -c1-16)" = "$H_CFG0" ]'
check "credentials identical after rollback" '[ "$(hashdir "$OPENCLAW_STATE_DIR/credentials")" = "$H_CRED0" ]'
check "external plugins reinstalled" '[ "$(ls "$OPENCLAW_STATE_DIR/npm/projects" 2>/dev/null | wc -l)" -ge 4 ]'
check "config valid after rollback" 'openclaw config validate >/dev/null 2>&1'

say "== RESULT: $FAIL failed checks =="
exit $FAIL
