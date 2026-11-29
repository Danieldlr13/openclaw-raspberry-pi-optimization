#!/usr/bin/env bash
# Resume el ÚLTIMO arranque del gateway leyendo el journal de systemd. No arranca ni cambia nada.
#
# Uso:
#   scripts/pi-lite/startup-report.sh <unidad> [--user]
#   scripts/pi-lite/startup-report.sh openclaw-gw            # servicio de sistema
#   scripts/pi-lite/startup-report.sh openclaw-gateway --user  # servicio de usuario
#
# Muestra: fases más lentas, carga por plugin, hitos (HTTP y WhatsApp escuchando),
# avisos de CPU saturada y, si el gateway está corriendo, su memoria y flags de Node.
#
# Revisa la salida antes de compartirla: puede incluir nombres de plugins, rutas y números.

set -u

UNIT="${1:-}"
if [ -z "$UNIT" ]; then
  echo "uso: $0 <unidad> [--user]   (ej.: $0 openclaw-gw)" >&2
  exit 2
fi
SCOPE=""
[ "${2:-}" = "--user" ] && SCOPE="--user"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT

# short-iso incluye año y zona horaria, necesarios para calcular los hitos.
if ! journalctl $SCOPE -u "$UNIT" -o short-iso --no-pager >"$TMP" 2>/dev/null || [ ! -s "$TMP" ]; then
  echo "No pude leer el journal de la unidad '$UNIT'." >&2
  echo "Prueba con sudo, o con --user si es un servicio de usuario." >&2
  exit 3
fi

node "$HERE/analyze-trace.mjs" "$TMP"

echo
echo "== Proceso del gateway ahora mismo =="
PID="$(pgrep -o -f '^openclaw-gateway' 2>/dev/null || true)"
if [ -z "$PID" ]; then
  echo "  (no encontré un proceso 'openclaw-gateway' en ejecución)"
else
  echo "  pid=$PID  RSS=$(( $(awk '/^VmRSS:/ {print $2}' "/proc/$PID/status" 2>/dev/null || echo 0) / 1024 )) MiB"
  # Solo las opciones de Node relevantes; no se imprime el entorno completo (puede contener claves).
  echo "  argumentos de Node:"
  tr '\0' ' ' <"/proc/$PID/cmdline" 2>/dev/null | grep -o -E -- '--max[-_a-z]*=?[0-9a-z%]*' | sed 's/^/    /' || true
  [ "${PIPESTATUS[1]:-1}" -ne 0 ] && echo "    (sin flags de memoria)"
  echo "  variables relevantes (solo estas tres):"
  if [ ! -r "/proc/$PID/environ" ]; then
    # El entorno de un proceso solo lo lee su dueño o root. Sin esto diríamos "sin definir" por error.
    echo "    (no se puede leer: ejecuta el script con sudo para verlas)"
  else
    for v in NODE_OPTIONS NODE_COMPILE_CACHE OPENCLAW_NO_RESPAWN; do
      val="$(tr '\0' '\n' <"/proc/$PID/environ" 2>/dev/null | grep -E "^$v=" | head -1)"
      echo "    ${val:-$v=<sin definir>}"
    done
  fi
fi
echo
echo "== Memoria del sistema =="
free -m
