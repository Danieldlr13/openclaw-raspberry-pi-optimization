#!/usr/bin/env bash
# Aplica un parche de iteración a tu config de OpenClaw con una copia de seguridad previa.
#
# Uso:
#   apply-iteration.sh <parche.json5>             # simulación (--dry-run), no escribe nada
#   apply-iteration.sh <parche.json5> --apply     # copia de seguridad + aplica + valida
#   apply-iteration.sh --restore <copia.json>     # restaura una copia (detén el gateway antes)
#
# `openclaw config patch` mezcla objetos de forma recursiva, reemplaza arreglos y borra con null
# (docs/cli/config.md, sección "config patch"). Por eso un parche de plugins no toca tu config
# de WhatsApp ni de modelos.

set -eu

BACKUP_DIR="${PI_LITE_OUT:-$HOME/pi-lite-bench}/config-backups"

if [ "${1:-}" = "--restore" ]; then
  BACKUP="${2:-}"
  if [ -z "$BACKUP" ] || [ ! -f "$BACKUP" ]; then
    echo "uso: $0 --restore <copia.json>" >&2
    exit 2
  fi
  PORT="${PI_LITE_PORT:-18789}"
  if [ "$(curl -s -o /dev/null -m 2 -w '%{http_code}' "http://127.0.0.1:$PORT/healthz" 2>/dev/null || true)" = "200" ]; then
    echo "Hay un gateway activo en el puerto $PORT. Detenlo antes de restaurar:" >&2
    echo "  sudo systemctl stop openclaw-gw   (o systemctl --user stop openclaw-gateway)" >&2
    exit 3
  fi
  CONFIG="$(openclaw config file)"
  cp -p "$BACKUP" "$CONFIG"
  echo "Restaurado $BACKUP -> $CONFIG"
  openclaw config validate
  exit 0
fi

PATCH="${1:-}"
MODE="${2:-}"
if [ -z "$PATCH" ] || [ ! -f "$PATCH" ]; then
  echo "uso: $0 <parche.json5> [--apply]" >&2
  exit 2
fi

# Una `plugins.allow` no vacía apaga todo plugin que no esté en la lista, incluso si tu config lo
# habilitó con enabled:true (src/plugins/config-activation-shared.ts). Por eso mostramos primero
# la sección plugins actual: revisa que nada que uses quede fuera.
echo "== Tu sección plugins actual (revisa entradas con enabled:true) =="
openclaw config get plugins --json || echo "(sin sección plugins)"
echo

echo "== Simulación: $PATCH =="
openclaw config patch --file "$PATCH" --dry-run

if [ "$MODE" != "--apply" ]; then
  echo
  echo "Solo simulación. Para aplicar: $0 $PATCH --apply"
  exit 0
fi

CONFIG="$(openclaw config file)"
mkdir -p "$BACKUP_DIR"
BACKUP="$BACKUP_DIR/openclaw.$(date +%Y%m%d-%H%M%S).$(basename "$PATCH" .json5).json"
cp -p "$CONFIG" "$BACKUP"
echo
echo "Copia de seguridad: $BACKUP"

openclaw config patch --file "$PATCH"
openclaw config validate
echo
echo "Aplicado. Reinicia el gateway para medir:  scripts/pi-lite/bench.sh <etiqueta>"
echo "Para deshacer:  $0 --restore $BACKUP"
