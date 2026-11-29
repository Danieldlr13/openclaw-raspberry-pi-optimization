#!/usr/bin/env bash
# Prueba de humo del paquete lite en CI. Instala el .tgz en un prefijo aislado, arranca el gateway con una
# config mínima y recoge los tiempos de preparación por plugin. NO usa credenciales reales.
#
# Uso: ci-smoke.sh <paquete.tgz> <directorio-de-resultados> [--pre-externos]
#   --pre-externos  Antes de arrancar, instala los 4 plugins como EXTERNOS desde npm (reproduce la Pi actual).
set -u
TGZ="$(readlink -f "$1")"; OUT="$2"; MODE="${3:-}"
mkdir -p "$OUT"; OUT="$(readlink -f "$OUT")"
PREFIX="$OUT/prefix"; export HOME="$OUT/home"; mkdir -p "$HOME"
export OPENCLAW_STATE_DIR="$HOME/.openclaw"
LOG="$OUT/gateway.log"; PORT=18789
say() { echo "[smoke] $*" | tee -a "$OUT/steps.log"; }

say "node $(node --version) | arch $(uname -m)"
say "instalando $(basename "$TGZ")"
npm install -g --prefix "$PREFIX" --ignore-scripts=false "$TGZ" >"$OUT/npm-install.log" 2>&1 \
  || { say "FALLO npm install -g (ver npm-install.log)"; tail -40 "$OUT/npm-install.log"; exit 10; }
export PATH="$PREFIX/bin:$PATH"
say "openclaw --version: $(openclaw --version 2>&1 | head -1)"

mkdir -p "$OPENCLAW_STATE_DIR"
cat >"$OPENCLAW_STATE_DIR/openclaw.json" <<'JSON'
{ "gateway": { "mode": "local", "bind": "loopback", "auth": { "mode": "token", "token": "ci-smoke-token" } },
  "channels": { "whatsapp": { "enabled": true } },
  "plugins": { "entries": {
      "whatsapp": { "enabled": true }, "duckduckgo": { "enabled": true },
      "codex": { "enabled": true }, "amazon-bedrock": { "enabled": true, "config": { "discovery": { "enabled": false } } } } } }
JSON

if [ "$MODE" = "--pre-externos" ]; then
  say "reproduciendo la Pi: instalando plugins como externos desde npm"
  for p in whatsapp amazon-bedrock-provider codex duckduckgo-plugin; do
    say "  plugins install npm:@openclaw/$p"
    timeout 900 openclaw plugins install "npm:@openclaw/$p" --acknowledge-install-policy-warning >>"$OUT/plugins-install.log" 2>&1 \
      && say "    ok" || say "    FALLO (ver plugins-install.log)"
  done
fi

say "validando config"; openclaw config validate >"$OUT/config-validate.log" 2>&1; say "  exit=$?"

say "arrancando gateway"
START=$(date +%s)
OPENCLAW_GATEWAY_STARTUP_TRACE=1 OPENCLAW_NO_RESPAWN=1 openclaw gateway run --port $PORT >"$LOG" 2>&1 &
PID=$!
READY=""
for i in $(seq 1 600); do
  kill -0 $PID 2>/dev/null || { say "el gateway terminó antes de estar listo"; break; }
  if [ "$(curl -s -o /dev/null -m 2 -w '%{http_code}' http://127.0.0.1:$PORT/startupz)" = "200" ]; then READY=$(( $(date +%s) - START )); break; fi
  sleep 1
done
say "startupz 200 a los: ${READY:-NO ALCANZADO}s"
sleep 5
say "RSS gateway (MiB): $(( $(awk '/^VmRSS:/{print $2}' /proc/$PID/status 2>/dev/null || echo 0) / 1024 ))"
kill -TERM $PID 2>/dev/null; sleep 5; kill -KILL $PID 2>/dev/null || true

say "== carga por plugin (log) =="
grep -E "plugins\.gateway-load\.plugin\.(whatsapp|amazon-bedrock|codex|duckduckgo|openai|memory-core)" "$LOG" | sed -E 's/\x1b\[[0-9;]*m//g' | tee "$OUT/plugin-load.txt" | cut -c1-260
say "== resumen =="; node "$(dirname "$0")/analyze-trace.mjs" "$LOG" 2>&1 | tee "$OUT/summary.txt" | head -60
exit 0
