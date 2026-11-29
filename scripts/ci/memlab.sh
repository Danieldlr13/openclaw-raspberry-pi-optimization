#!/usr/bin/env bash
# Memory/CPU lab in CI. Installs the .tgz, applies one VARIANT and samples the idle gateway's RSS, threads and CPU time.
# A variant is a list of tokens joined by '+' (or 'base'):
#   config:       ui (gateway.controlUi.enabled=false)  update  skills  diag  cron
#   environment:  arena2 (MALLOC_ARENA_MAX=2)  semi4 (NODE_OPTIONS=--max-semi-space-size=4)
# No credentials are used. Usage: memlab.sh <lite.tgz> <output-dir> <variant>
set -u
TGZ="$(readlink -f "$1")"; OUT="$2"; VARIANT="$3"
mkdir -p "$OUT"; OUT="$(readlink -f "$OUT")"
HERE="$(cd "$(dirname "$0")" && pwd)"
export HOME="$OUT/home"; mkdir -p "$HOME"; export OPENCLAW_STATE_DIR="$HOME/.openclaw"
PREFIX="$OUT/prefix"; PORT=18789; LOG="$OUT/gateway.log"
say() { echo "[memlab:$VARIANT] $*" | tee -a "$OUT/steps.log"; }
has() { [[ "+$VARIANT+" == *"+$1+"* ]]; }

npm install -g --prefix "$PREFIX" "$TGZ" >"$OUT/npm-install.log" 2>&1 || { say "FAIL npm install"; tail -20 "$OUT/npm-install.log"; exit 10; }
export PATH="$PREFIX/bin:$PATH"; mkdir -p "$OPENCLAW_STATE_DIR"

VARIANT="+$VARIANT+" node -e '
const v = process.env.VARIANT; const has = (n) => v.includes("+" + n + "+");
const c = { gateway: { mode: "local", bind: "loopback", auth: { mode: "token", token: "ci-memlab-token" } },
  channels: { whatsapp: { enabled: true } },
  plugins: { entries: { whatsapp: { enabled: true }, duckduckgo: { enabled: true }, codex: { enabled: true },
    "amazon-bedrock": { enabled: true, config: { discovery: { enabled: false } } } } } };
if (has("update")) c.update = { checkOnStart: false };
if (has("skills")) c.skills = { load: { watch: false } };
if (has("diag")) c.diagnostics = { enabled: false };
if (has("cron")) c.cron = { enabled: false };
if (has("ui")) c.gateway.controlUi = { enabled: false };
require("fs").writeFileSync(process.env.OPENCLAW_STATE_DIR + "/openclaw.json", JSON.stringify(c, null, 2));'
say "config as seen by openclaw: controlUi.enabled=$(openclaw config get gateway.controlUi.enabled 2>&1 | tail -1)"
openclaw config validate >"$OUT/validate.log" 2>&1; RC=$?; say "config validate exit=$RC"
[ $RC -ne 0 ] && { head -20 "$OUT/validate.log"; exit 11; }

ENVV=(OPENCLAW_GATEWAY_STARTUP_TRACE=1 OPENCLAW_NO_RESPAWN=1)
has arena2 && ENVV+=(MALLOC_ARENA_MAX=2)
has semi4 && ENVV+=(NODE_OPTIONS=--max-semi-space-size=4)
say "environment: ${ENVV[*]}"
env "${ENVV[@]}" openclaw gateway run --port $PORT >"$LOG" 2>&1 &
PID=$!
T_START=$SECONDS; READY=""
for _ in $(seq 1 300); do
  kill -0 $PID 2>/dev/null || { say "the gateway died on startup"; tail -15 "$LOG"; exit 12; }
  [ "$(curl -s -o /dev/null -m 2 -w '%{http_code}' http://127.0.0.1:$PORT/startupz)" = "200" ] && { READY=$((SECONDS-T_START)); break; }
  sleep 1
done
say "startupz 200 after ${READY:-NEVER}s"
say "GET / -> HTTP $(curl -s -o /dev/null -m 3 -w '%{http_code}' http://127.0.0.1:$PORT/) (404 = Control UI off)"
say "visible CPUs: $(nproc) | $(lscpu | grep -m1 -i 'Model name' | cut -d: -f2 | xargs)"

echo "variant,t_s,rss_mib,peak_mib,threads,anon_mib,cpu_s" >"$OUT/series.csv"
snap() {
  local rss hwm thr anon cpu
  rss=$(awk '/^VmRSS:/{print int($2/1024)}' /proc/$PID/status); hwm=$(awk '/^VmHWM:/{print int($2/1024)}' /proc/$PID/status)
  thr=$(ls /proc/$PID/task | wc -l); anon=$(awk '/^Anonymous:/{s+=$2} END{print int(s/1024)}' /proc/$PID/smaps_rollup 2>/dev/null || echo 0)
  cpu=$(awk '{printf "%d", ($14+$15)/100}' /proc/$PID/stat 2>/dev/null || echo 0)   # utime+stime of all threads, seconds
  say "t+$1s RSS=${rss}MiB peak=${hwm}MiB threads=${thr} anon=${anon}MiB cpu=${cpu}s"
  echo "$VARIANT,$1,$rss,$hwm,$thr,$anon,$cpu" >>"$OUT/series.csv"
}
prev=0
for t in 5 30 90 180 300 600; do sleep $((t-prev)); prev=$t; kill -0 $PID 2>/dev/null || { say "died at t+$t"; break; }; snap $t; done
kill -TERM $PID 2>/dev/null; sleep 5; kill -KILL $PID 2>/dev/null || true
: "$HERE"
exit 0
