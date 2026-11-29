#!/usr/bin/env bash
# Mide un arranque del gateway de OpenClaw en primer plano.
#
# Registra: tiempo hasta /healthz, /startupz y /readyz; RSS del árbol de procesos; swap;
# y guarda el log con OPENCLAW_GATEWAY_STARTUP_TRACE=1 para ver qué fase tarda.
#
# Uso:   scripts/pi-lite/bench.sh <etiqueta>
# Ej.:   scripts/pi-lite/bench.sh baseline
#
# Antes de correrlo, detén el servicio para que no compita por el puerto ni por el lock de estado:
#   sudo systemctl stop openclaw-gw            (servicio de sistema)
#   systemctl --user stop openclaw-gateway     (servicio de usuario)
#
# Ejecútalo con el MISMO usuario que corre el servicio (estado y config son por usuario):
#   sudo -u openclaw -H scripts/pi-lite/bench.sh baseline
#
# Variables opcionales:
#   PI_LITE_PORT          puerto del gateway (18789)
#   PI_LITE_TIMEOUT       segundos máximos hasta /startupz 200 (1200)
#   PI_LITE_READY_GRACE   segundos extra para /readyz tras /startupz 200 (60)
#   PI_LITE_SETTLE        segundos de reposo tras quedar listo, para medir RSS estable (20)
#   PI_LITE_OUT           directorio de resultados (~/pi-lite-bench)
#   PI_LITE_GATEWAY_CMD   comando a lanzar (por defecto: openclaw gateway run --port <puerto>)
#
# El script no cambia NODE_OPTIONS, NODE_COMPILE_CACHE ni OPENCLAW_NO_RESPAWN: expórtalos tú
# antes de llamarlo si quieres medirlos. Se imprimen en el resumen para que quede registro.

set -u

LABEL="${1:-}"
if [ -z "$LABEL" ]; then
  echo "uso: $0 <etiqueta>" >&2
  exit 2
fi

PORT="${PI_LITE_PORT:-18789}"
TIMEOUT="${PI_LITE_TIMEOUT:-1200}"
READY_GRACE="${PI_LITE_READY_GRACE:-60}"
SETTLE="${PI_LITE_SETTLE:-20}"
BASE_OUT="${PI_LITE_OUT:-$HOME/pi-lite-bench}"
GATEWAY_CMD="${PI_LITE_GATEWAY_CMD:-openclaw gateway run --port $PORT}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

OUT_DIR="$BASE_OUT/$(date +%Y%m%d-%H%M%S)-$LABEL"
mkdir -p "$OUT_DIR"
LOG="$OUT_DIR/gateway.log"
CSV="$OUT_DIR/samples.csv"
SUMMARY="$OUT_DIR/summary.txt"

http_code() {
  curl -s -o /dev/null -m 2 -w "%{http_code}" "http://127.0.0.1:$PORT$1" 2>/dev/null || true
}

# Si ya contesta alguien en el puerto, medir sería engañoso.
if [ "$(http_code /healthz)" = "200" ]; then
  echo "Ya hay un gateway respondiendo en el puerto $PORT." >&2
  echo "Detén el servicio primero (ej.: sudo systemctl stop openclaw-gw)." >&2
  exit 3
fi

# Suma el RSS (KiB) del proceso raíz y de todos sus descendientes.
tree_rss_kb() {
  ps -eo pid=,ppid=,rss= 2>/dev/null | awk -v root="$1" '
    { pp[$1] = $2; rss[$1] = $3; ids[NR] = $1 }
    END {
      for (i = 1; i <= NR; i++) {
        p = ids[i]; q = p
        while (q != "" && q != 0) {
          if (q == root) { sum += rss[p]; break }
          q = pp[q]
        }
      }
      print sum + 0
    }'
}

# Lista cada proceso del árbol (raíz y descendientes) con su RSS, de mayor a menor.
# Sirve para ver cuánta memoria ocupa cada hijo (por ejemplo el app-server de Codex).
tree_procs() {
  ps -eo pid=,ppid=,rss=,args= 2>/dev/null | awk -v root="$1" '
    {
      pid = $1; pp[pid] = $2; rss[pid] = $3
      $1 = ""; $2 = ""; $3 = ""; sub(/^ +/, "")
      args[pid] = $0; ids[++n] = pid
    }
    END {
      for (i = 1; i <= n; i++) {
        p = ids[i]; q = p
        while (q != "" && q != 0) {
          if (q == root) { printf "%8d MiB  pid=%s  %s\n", rss[p] / 1024, p, substr(args[p], 1, 140); break }
          q = pp[q]
        }
      }
    }' | sort -rn
}

swap_used_kb() {
  awk '/^SwapTotal:/ { t = $2 } /^SwapFree:/ { f = $2 } END { print t - f }' /proc/meminfo 2>/dev/null || echo 0
}

{
  echo "etiqueta:        $LABEL"
  echo "fecha:           $(date -Is)"
  echo "comando:         $GATEWAY_CMD"
  echo "kernel/arch:     $(uname -sr) $(uname -m)"
  echo "node:            $(node --version 2>/dev/null || echo 'no encontrado')"
  echo "memoria total:   $(awk '/^MemTotal:/ { printf "%d MiB", $2 / 1024 }' /proc/meminfo)"
  echo "swap total:      $(awk '/^SwapTotal:/ { printf "%d MiB", $2 / 1024 }' /proc/meminfo)"
  echo "NODE_OPTIONS:    ${NODE_OPTIONS:-<sin definir>}"
  echo "NODE_COMPILE_CACHE:     ${NODE_COMPILE_CACHE:-<sin definir>}"
  echo "OPENCLAW_NO_RESPAWN:    ${OPENCLAW_NO_RESPAWN:-<sin definir>}"
  echo
} >"$SUMMARY"

echo "elapsed_s,rss_kb,swap_kb,healthz,startupz,readyz" >"$CSV"

echo "Lanzando gateway (etiqueta: $LABEL). Resultados en: $OUT_DIR"
OPENCLAW_GATEWAY_STARTUP_TRACE=1 bash -c "exec $GATEWAY_CMD" >"$LOG" 2>&1 &
GW_PID=$!

STARTED=$SECONDS
STARTUP_OK_AT=""
READY_OK_AT=""
STOP_REASON=""

while true; do
  NOW=$((SECONDS - STARTED))

  if ! kill -0 "$GW_PID" 2>/dev/null; then
    STOP_REASON="el proceso terminó antes de quedar listo (revisa $LOG)"
    break
  fi

  H=$(http_code /healthz)
  S=$(http_code /startupz)
  R=$(http_code /readyz)
  echo "$NOW,$(tree_rss_kb "$GW_PID"),$(swap_used_kb),$H,$S,$R" >>"$CSV"

  if [ -z "$STARTUP_OK_AT" ] && [ "$S" = "200" ]; then
    STARTUP_OK_AT=$NOW
    echo "  /startupz 200 a los ${NOW}s"
  fi
  if [ -z "$READY_OK_AT" ] && [ "$R" = "200" ]; then
    READY_OK_AT=$NOW
    echo "  /readyz 200 a los ${NOW}s"
    STOP_REASON="listo"
    break
  fi
  if [ -n "$STARTUP_OK_AT" ] && [ $((NOW - STARTUP_OK_AT)) -ge "$READY_GRACE" ]; then
    STOP_REASON="/startupz 200 pero /readyz no llegó a 200 en ${READY_GRACE}s (puede ser normal si WhatsApp no está vinculado)"
    break
  fi
  if [ "$NOW" -ge "$TIMEOUT" ]; then
    STOP_REASON="tiempo máximo (${TIMEOUT}s) sin /startupz 200"
    break
  fi
  if [ $((NOW % 30)) -eq 0 ] && [ "$NOW" -gt 0 ]; then
    echo "  ... ${NOW}s, RSS $(( $(tree_rss_kb "$GW_PID") / 1024 )) MiB"
  fi
  sleep 1
done

# Reposo para medir memoria estable después de quedar listo.
if kill -0 "$GW_PID" 2>/dev/null && [ -n "$STARTUP_OK_AT" ]; then
  END_SETTLE=$((SECONDS + SETTLE))
  while [ "$SECONDS" -lt "$END_SETTLE" ] && kill -0 "$GW_PID" 2>/dev/null; do
    NOW=$((SECONDS - STARTED))
    echo "$NOW,$(tree_rss_kb "$GW_PID"),$(swap_used_kb),$(http_code /healthz),$(http_code /startupz),$(http_code /readyz)" >>"$CSV"
    sleep 2
  done
fi

# Foto de los procesos del árbol justo antes de parar (memoria estable, con hijos incluidos).
PROCS_FILE="$OUT_DIR/processes.txt"
: >"$PROCS_FILE"
if kill -0 "$GW_PID" 2>/dev/null; then
  tree_procs "$GW_PID" >"$PROCS_FILE"
fi

# Parada ordenada; SIGKILL solo si no cierra a tiempo.
if kill -0 "$GW_PID" 2>/dev/null; then
  kill -TERM "$GW_PID" 2>/dev/null
  for _ in $(seq 1 90); do
    kill -0 "$GW_PID" 2>/dev/null || break
    sleep 1
  done
  if kill -0 "$GW_PID" 2>/dev/null; then
    echo "El gateway no cerró en 90s tras SIGTERM; enviando SIGKILL." >&2
    kill -KILL "$GW_PID" 2>/dev/null
  fi
fi
wait "$GW_PID" 2>/dev/null

{
  echo "motivo de fin:   $STOP_REASON"
  echo
  echo "== Procesos del árbol antes de parar (RSS, mayor a menor) =="
  if [ -s "$PROCS_FILE" ]; then
    sed 's/^/  /' "$PROCS_FILE"
  else
    echo "  (el proceso ya había terminado)"
  fi
  echo
  node "$HERE/analyze-trace.mjs" "$LOG" "$CSV"
} >>"$SUMMARY" 2>&1

echo
cat "$SUMMARY"
echo
echo "Guardado en: $OUT_DIR"
