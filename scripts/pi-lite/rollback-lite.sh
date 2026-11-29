#!/usr/bin/env bash
# Vuelve al paquete oficial de OpenClaw 2026.11.10 y restaura la config y las credenciales de una copia de seguridad.
#
#   rollback-lite.sh <directorio-de-copia> [--service <unidad>] [--system|--user] [--no-service] [--restore-state] [--start-cmd <cmd>]
#   --start-cmd  Cómo volver a arrancar (ej.: 'claw on'); necesario si la unidad es transitoria.
#
# Por defecto restaura: paquete oficial + openclaw.json + credenciales. Con --restore-state restaura además el
# estado completo (sesiones, bases SQLite): solo si algo del estado se dañó, porque pierde lo ocurrido desde la copia.
set -u
BK=""; UNIT="openclaw-gw"; SCOPE=system; NOSVC=0; RSTATE=0; STARTCMD=""
while [ $# -gt 0 ]; do
  case "$1" in
    --service) UNIT="$2"; shift;; --start-cmd) STARTCMD="$2"; shift;; --system) SCOPE=system;; --user) SCOPE=user;;
    --no-service) NOSVC=1;; --restore-state) RSTATE=1;;
    -*) echo "opción desconocida: $1" >&2; exit 2;; *) BK="$1";;
  esac; shift
done
[ -d "$BK" ] || { echo "uso: $0 <directorio-de-copia> [opciones]" >&2; exit 2; }
STATE="${OPENCLAW_STATE_DIR:-$HOME/.openclaw}"
say()  { echo "[rollback] $*"; }
ctl()  { if [ "$SCOPE" = system ]; then sudo systemctl "$@"; else systemctl --user "$@"; fi; }
[ -f "$BK/openclaw.json" ] || { echo "la copia no tiene openclaw.json: $BK" >&2; exit 1; }

[ "$NOSVC" = 0 ] && { say "parando $UNIT"; ctl stop "$UNIT"; }

say "reinstalando el paquete oficial openclaw@2026.11.10"
npm install -g openclaw@2026.11.10 > "$BK/rollback-npm.log" 2>&1 || { echo "falló npm install (ver $BK/rollback-npm.log)" >&2; exit 1; }
say "versión: $(openclaw --version 2>&1 | head -1)"

CONFIG_PATH="$(grep -o 'config=[^ ]*' "$BK/info.txt" | cut -d= -f2)"; CONFIG_PATH="${CONFIG_PATH:-$STATE/openclaw.json}"
say "restaurando config -> $CONFIG_PATH"; cp -p "$BK/openclaw.json" "$CONFIG_PATH"
if [ -f "$BK/credentials.tgz" ]; then say "restaurando credenciales"; tar -xzf "$BK/credentials.tgz" -C "$STATE"; fi
if [ "$RSTATE" = 1 ] && [ -f "$BK/state-minus-npm.tgz" ]; then say "restaurando estado completo"; tar -xzf "$BK/state-minus-npm.tgz" -C "$STATE"; fi

# Quita el drop-in del lite (variables de memoria) para dejar la unidad como estaba.
if [ "$NOSVC" = 0 ]; then
  if [ "$SCOPE" = system ]; then F="/etc/systemd/system/$UNIT.service.d/pi-lite.conf"; [ -f "$F" ] && sudo rm -f "$F" && sudo systemctl daemon-reload
  else F="$HOME/.config/systemd/user/$UNIT.service.d/pi-lite.conf"; [ -f "$F" ] && rm -f "$F" && systemctl --user daemon-reload; fi
fi

say "reinstalando los plugins externos que tenías (el paquete oficial no los incluye)"
for p in whatsapp amazon-bedrock-provider codex duckduckgo-plugin; do
  openclaw plugins install "npm:@openclaw/$p@2026.11.10" --acknowledge-install-policy-warning >> "$BK/rollback-plugins.log" 2>&1 \
    && say "  ok @openclaw/$p" || say "  AVISO: no pude reinstalar @openclaw/$p (ver $BK/rollback-plugins.log)"
done
openclaw config validate >/dev/null 2>&1 && say "config válida" || say "AVISO: la config no valida"
if [ "$NOSVC" = 0 ]; then
  if [ -n "$STARTCMD" ]; then say "arrancando con: $STARTCMD"; eval "$STARTCMD"; else say "arrancando $UNIT"; ctl start "$UNIT"; fi
fi
say "LISTO. Tardará lo de siempre en arrancar (los plugins externos vuelven a prepararse)."
