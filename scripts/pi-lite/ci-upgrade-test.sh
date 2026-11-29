#!/usr/bin/env bash
# Prueba en CI el camino REAL de la Pi: paquete oficial 2026.11.10 + 4 plugins externos -> instalar lite -> volver atrás.
# Uso: ci-upgrade-test.sh <lite.tgz> <salida>
set -u
LITE="$(readlink -f "$1")"; OUT="$2"; mkdir -p "$OUT"; OUT="$(readlink -f "$OUT")"
export HOME="$OUT/home"; mkdir -p "$HOME"; export OPENCLAW_STATE_DIR="$HOME/.openclaw"
export NPM_CONFIG_PREFIX="$OUT/prefix"; export PATH="$NPM_CONFIG_PREFIX/bin:$PATH"
HERE="$(cd "$(dirname "$0")" && pwd)"; FAIL=0; LOG="$OUT/test.log"; PORT=18789
say()   { echo "[upgrade-test] $*" | tee -a "$LOG"; }
check() { if eval "$2"; then say "  OK   $1"; else say "  FALLO $1"; FAIL=$((FAIL+1)); fi; }
hashdir() { (cd "$1" && find . -type f -exec sha256sum {} + 2>/dev/null | sort | sha256sum | cut -c1-16); }
cfgval()  { node -e 'const c=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const g=(o,p)=>p.split(".").reduce((a,k)=>a?.[k],o);console.log(JSON.stringify(g(c,process.argv[2])))' "$OPENCLAW_STATE_DIR/openclaw.json" "$1"; }

say "== 1. Estado inicial: paquete oficial 2026.11.10 (como la Pi) =="
npm install -g openclaw@2026.11.10 >"$OUT/official-install.log" 2>&1 || { say "FALLO instalar oficial"; tail -20 "$OUT/official-install.log"; exit 10; }
say "versión: $(openclaw --version 2>&1 | head -1)"
mkdir -p "$OPENCLAW_STATE_DIR/credentials/whatsapp/default"
echo '{"noiseKey":"fake","registrationId":4321}' > "$OPENCLAW_STATE_DIR/credentials/whatsapp/default/creds.json"
cat >"$OPENCLAW_STATE_DIR/openclaw.json" <<'JSON'
{ "gateway": { "mode": "local", "bind": "loopback", "auth": { "mode": "token", "token": "ci-upgrade-token" } },
  "channels": { "whatsapp": { "enabled": true } },
  "plugins": { "entries": { "whatsapp": { "enabled": true }, "duckduckgo": { "enabled": true }, "codex": { "enabled": true },
    "amazon-bedrock": { "enabled": true, "config": { "discovery": { "enabled": false } } } } } }
JSON
for p in whatsapp amazon-bedrock-provider codex duckduckgo-plugin; do
  openclaw plugins install "npm:@openclaw/$p@2026.11.10" --acknowledge-install-policy-warning >>"$OUT/ext-install.log" 2>&1 && say "  plugin externo ok: $p" || say "  FALLO plugin externo: $p"
done
openclaw config validate >/dev/null 2>&1; say "config inicial valida: exit=$?"
H_CFG0="$(sha256sum "$OPENCLAW_STATE_DIR/openclaw.json" | cut -c1-16)"; H_CRED0="$(hashdir "$OPENCLAW_STATE_DIR/credentials")"
EXT0="$(ls "$OPENCLAW_STATE_DIR/npm/projects" 2>/dev/null | wc -l)"; say "plugins externos en disco: $EXT0"

say "== 2. --dry-run no debe cambiar nada =="
bash "$HERE/install-lite.sh" "$LITE" --dry-run --no-service >"$OUT/dryrun.log" 2>&1; say "  exit=$?"
check "tras dry-run el paquete sigue siendo el oficial (sin whatsapp dentro de dist)" '[ ! -f "$NPM_CONFIG_PREFIX/lib/node_modules/openclaw/dist/extensions/whatsapp/openclaw.plugin.json" ]'
check "config intacta tras dry-run" '[ "$(sha256sum "$OPENCLAW_STATE_DIR/openclaw.json" | cut -c1-16)" = "$H_CFG0" ]'
check "credenciales intactas tras dry-run" '[ "$(hashdir "$OPENCLAW_STATE_DIR/credentials")" = "$H_CRED0" ]'
tail -5 "$OUT/dryrun.log" | sed 's/^/    /' | tee -a "$LOG"

say "== 3. Instalación real del lite (sin systemd) =="
export PI_LITE_BACKUPS="$OUT/backups"
bash "$HERE/install-lite.sh" "$LITE" --no-service >"$OUT/install.log" 2>&1; RC=$?; say "  exit=$RC"; tail -25 "$OUT/install.log" | sed 's/^/    /' | tee -a "$LOG"
BKDIR="$(ls -d "$PI_LITE_BACKUPS"/* 2>/dev/null | tail -1)"; say "copia: $BKDIR"
check "install-lite terminó bien" '[ "$RC" = 0 ]'
check "versión lite instalada (2026.11.10)" '[[ "$(openclaw --version 2>&1)" == *2026.11.10* ]]'
check "los 4 plugins están en dist/extensions del paquete" 'for i in whatsapp amazon-bedrock codex duckduckgo; do [ -f "$NPM_CONFIG_PREFIX/lib/node_modules/openclaw/dist/extensions/$i/openclaw.plugin.json" ] || exit 1; done'
check "credenciales de WhatsApp idénticas" '[ "$(hashdir "$OPENCLAW_STATE_DIR/credentials")" = "$H_CRED0" ]'
check "channels.whatsapp sigue en la config" '[ "$(cfgval channels.whatsapp.enabled)" = true ]'
check "plugins.entries.whatsapp.enabled sigue true" '[ "$(cfgval plugins.entries.whatsapp.enabled)" = true ]'
check "Control UI apagado" '[ "$(cfgval gateway.controlUi.enabled)" = false ]'
check "update.checkOnStart=false" '[ "$(cfgval update.checkOnStart)" = false ]'
check "el token del gateway se conserva" '[ "$(cfgval gateway.auth.token)" = "\"ci-upgrade-token\"" ]'
check "existe copia de config, credenciales y estado" '[ -f "$BKDIR/openclaw.json" ] && [ -f "$BKDIR/credentials.tgz" ] && [ -f "$BKDIR/state-minus-npm.tgz" ]'
check "config valida" 'openclaw config validate >/dev/null 2>&1'

say "== 4. Arranque del lite instalado =="
OPENCLAW_GATEWAY_STARTUP_TRACE=1 OPENCLAW_NO_RESPAWN=1 MALLOC_ARENA_MAX=2 NODE_OPTIONS=--max-semi-space-size=4 openclaw gateway run --port $PORT >"$OUT/gateway.log" 2>&1 &
PID=$!; T0=$SECONDS; READY=""
for i in $(seq 1 300); do kill -0 $PID 2>/dev/null || break; [ "$(curl -s -o /dev/null -m 2 -w '%{http_code}' http://127.0.0.1:$PORT/startupz)" = 200 ] && { READY=$((SECONDS-T0)); break; }; sleep 1; done
say "startupz 200 en ${READY:-NO}s"; sleep 20
say "RSS tras 20 s de reposo: $(( $(awk '/^VmRSS:/{print $2}' /proc/$PID/status 2>/dev/null || echo 0) / 1024 )) MiB"
UIHTTP="$(curl -s -o /dev/null -m 3 -w '%{http_code}' http://127.0.0.1:$PORT/ )"; say "GET / (Control UI apagado): HTTP $UIHTTP"
kill -TERM $PID 2>/dev/null; sleep 4; kill -KILL $PID 2>/dev/null || true
grep -E "plugins\.gateway-load\.plugin\.(whatsapp|amazon-bedrock|codex|duckduckgo)" "$OUT/gateway.log" | sed -E 's/\x1b\[[0-9;]*m//g' | sed -E 's/.*plugin\.([a-z-]+) .*modulePreparationMs=([0-9.]+).*/    \1 modulePreparationMs=\2/' | tee -a "$LOG"
check "arrancó" '[ -n "$READY" ]'
check "preparación de whatsapp < 100 ms" 'awk -v v="$(grep -E "plugin\.whatsapp " "$OUT/gateway.log" | sed -E "s/.*modulePreparationMs=([0-9.]+).*/\1/" | head -1)" "BEGIN{exit !(v!=\"\" && v<100)}"'

say "== 5. Vuelta atrás =="
bash "$HERE/rollback-lite.sh" "$BKDIR" --no-service >"$OUT/rollback.log" 2>&1; RC=$?; say "  exit=$RC"; tail -12 "$OUT/rollback.log" | sed 's/^/    /' | tee -a "$LOG"
check "rollback terminó bien" '[ "$RC" = 0 ]'
check "vuelve el paquete oficial (sin plugins externos dentro de dist)" '[ ! -f "$NPM_CONFIG_PREFIX/lib/node_modules/openclaw/dist/extensions/whatsapp/openclaw.plugin.json" ]'
check "config restaurada idéntica" '[ "$(sha256sum "$OPENCLAW_STATE_DIR/openclaw.json" | cut -c1-16)" = "$H_CFG0" ]'
check "credenciales idénticas tras rollback" '[ "$(hashdir "$OPENCLAW_STATE_DIR/credentials")" = "$H_CRED0" ]'
check "plugins externos reinstalados" '[ "$(ls "$OPENCLAW_STATE_DIR/npm/projects" 2>/dev/null | wc -l)" -ge 4 ]'
check "config valida tras rollback" 'openclaw config validate >/dev/null 2>&1'

say "== RESULTADO: $FAIL comprobaciones fallidas =="
exit $FAIL
