#!/usr/bin/env bash
# Laboratorio de memoria en CI: instala el .tgz, aplica UNA variante de configuración y mide RSS y threads
# del gateway en reposo a distintos tiempos. Sin credenciales. Uso: ci-memlab.sh <tgz> <salida> <variante>
set -u
TGZ="$(readlink -f "$1")"; OUT="$2"; VARIANT="$3"
mkdir -p "$OUT"; OUT="$(readlink -f "$OUT")"
export HOME="$OUT/home"; mkdir -p "$HOME"; export OPENCLAW_STATE_DIR="$HOME/.openclaw"
PREFIX="$OUT/prefix"; PORT=18789; LOG="$OUT/gateway.log"
say() { echo "[memlab:$VARIANT] $*" | tee -a "$OUT/steps.log"; }

npm install -g --prefix "$PREFIX" "$TGZ" >"$OUT/npm-install.log" 2>&1 || { say "FALLO npm install"; tail -20 "$OUT/npm-install.log"; exit 10; }
export PATH="$PREFIX/bin:$PATH"; mkdir -p "$OPENCLAW_STATE_DIR"

# Config base + modificaciones de la variante (se construye con node para no depender de jq).
VARIANT="$VARIANT" node -e '
const v = process.env.VARIANT;
const c = { gateway: { mode: "local", bind: "loopback", auth: { mode: "token", token: "ci-memlab-token" } },
  channels: { whatsapp: { enabled: true } },
  plugins: { entries: { whatsapp: { enabled: true }, duckduckgo: { enabled: true }, codex: { enabled: true },
    "amazon-bedrock": { enabled: true, config: { discovery: { enabled: false } } } } } };
const has = (n) => v === "todo" || v === n;
if (has("update")) c.update = { checkOnStart: false };
if (has("skills")) c.skills = { load: { watch: false } };
if (has("diag")) c.diagnostics = { enabled: false };
if (has("cron")) c.cron = { enabled: false };
if (has("ui")) c.gateway.controlUi = { enabled: false };
require("fs").writeFileSync(process.env.OPENCLAW_STATE_DIR + "/openclaw.json", JSON.stringify(c, null, 2));
console.log("config:", JSON.stringify({update:c.update, skills:c.skills, diagnostics:c.diagnostics, cron:c.cron, controlUi:c.gateway.controlUi}));
' | tee -a "$OUT/steps.log"

openclaw config validate >"$OUT/validate.log" 2>&1; RC=$?; say "config validate exit=$RC"
[ $RC -ne 0 ] && { say "CONFIG INVÁLIDA para esta variante:"; head -20 "$OUT/validate.log"; exit 11; }

EXTRA_ENV=()
[ "$VARIANT" = "heap1024" ] && EXTRA_ENV=(NODE_OPTIONS=--max-old-space-size=1024)
env "${EXTRA_ENV[@]}" OPENCLAW_GATEWAY_STARTUP_TRACE=1 OPENCLAW_NO_RESPAWN=1 openclaw gateway run --port $PORT >"$LOG" 2>&1 &
PID=$!
for i in $(seq 1 300); do
  kill -0 $PID 2>/dev/null || { say "el gateway murió"; tail -20 "$LOG"; exit 12; }
  [ "$(curl -s -o /dev/null -m 2 -w '%{http_code}' http://127.0.0.1:$PORT/startupz)" = "200" ] && break
  sleep 1
done
T0=$SECONDS; say "startupz 200 tras ${T0}s"

snap() { # etiqueta
  local rss hwm thr; rss=$(awk '/^VmRSS:/{print int($2/1024)}' /proc/$PID/status); hwm=$(awk '/^VmHWM:/{print int($2/1024)}' /proc/$PID/status)
  thr=$(ls /proc/$PID/task | wc -l)
  say "t+$1s  RSS=${rss}MiB  pico=${hwm}MiB  threads=${thr}"
  echo "$VARIANT,$1,$rss,$hwm,$thr" >>"$OUT/series.csv"
}
echo "variante,t_s,rss_mib,pico_mib,threads" >"$OUT/series.csv"
sleep 5;  snap 5
sleep 25; snap 30
sleep 60; snap 90
sleep 90; snap 180
kill -TERM $PID 2>/dev/null; sleep 5; kill -KILL $PID 2>/dev/null || true
exit 0
