#!/usr/bin/env bash
# Instala el paquete lite de OpenClaw en una Raspberry Pi, con copia de seguridad y vuelta atrás.
#
# Ejecútalo con el MISMO usuario que corre el gateway (el que tiene `openclaw` y su Node en el PATH).
#
#   install-lite.sh <paquete.tgz> [--dry-run] [--no-service] [--keep-ui] [--service <unidad>] [--system|--user]
#
#   --dry-run     Solo comprueba y muestra qué haría. No cambia nada.
#   --no-service  No toca systemd (para pruebas). Tampoco arranca ni para el gateway.
#   --keep-ui     No apaga el Control UI (por defecto se apaga: ahorra ~200 MiB).
#   --service     Nombre de la unidad systemd (por defecto: openclaw-gw).
#   --start-cmd   Comando para volver a arrancar el gateway (ej.: 'claw on'). OBLIGATORIO si la unidad es
#                 transitoria (creada con systemd-run): al pararla desaparece y `systemctl start` ya no la encuentra.
#   --system      La unidad es de sistema (usa sudo). Es el valor por defecto.
#   --user        La unidad es de usuario (systemctl --user).
#
# Lo que hace, en orden: comprobaciones -> copia de seguridad -> parar servicio -> instalar paquete ->
# `openclaw doctor --fix` (quita las copias externas de los plugins) -> parche de config -> drop-in systemd ->
# arrancar -> verificar. Si algo falla antes de instalar, no queda nada cambiado salvo la copia de seguridad.
set -u

TGZ=""; DRY=0; NOSVC=0; KEEPUI=0; UNIT="openclaw-gw"; SCOPE="system"; STARTCMD=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1;; --no-service) NOSVC=1;; --keep-ui) KEEPUI=1;;
    --service) UNIT="$2"; shift;; --start-cmd) STARTCMD="$2"; shift;; --system) SCOPE=system;; --user) SCOPE=user;;
    -h|--help) sed -n 2,20p "$0"; exit 0;;
    -*) echo "opción desconocida: $1" >&2; exit 2;;
    *) TGZ="$1";;
  esac; shift
done
[ -n "$TGZ" ] && [ -f "$TGZ" ] || { echo "uso: $0 <paquete.tgz> [opciones]" >&2; exit 2; }
TGZ="$(readlink -f "$TGZ")"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE="${OPENCLAW_STATE_DIR:-$HOME/.openclaw}"
BK="${PI_LITE_BACKUPS:-$HOME/pi-lite-backups}/$(date +%Y%m%d-%H%M%S)"

say()  { echo "[install] $*"; }
fail() { echo "[install] ERROR: $*" >&2; exit 1; }
run()  { if [ "$DRY" = 1 ]; then echo "[dry-run] $*"; else eval "$@"; fi; }
ctl()  { if [ "$SCOPE" = system ]; then sudo systemctl "$@"; else systemctl --user "$@"; fi; }

# ---------- 1. Comprobaciones previas (no cambian nada) ----------
say "comprobaciones previas"
command -v openclaw >/dev/null || fail "no encuentro 'openclaw' en el PATH. ¿Estás con el usuario del gateway?"
command -v node >/dev/null || fail "no encuentro 'node'"
NODE_V="$(node --version)"; case "$NODE_V" in v24.*|v26.*) ;; *) fail "Node $NODE_V no sirve; se necesita 24.x o 26.x";; esac
CUR="$(openclaw --version 2>&1 | head -1)"; say "versión actual: $CUR | node $NODE_V | $(uname -m)"
case "$CUR" in *2026.11.10*) ;; *) fail "este paquete es 2026.11.10 y tu versión es distinta ($CUR). No se instala sobre otra versión.";; esac
[ "$(uname -m)" = aarch64 ] || say "AVISO: la arquitectura no es aarch64"
[ -d "$STATE" ] || fail "no existe el directorio de estado $STATE"
[ -f "$STATE/openclaw.json" ] || say "AVISO: no hay $STATE/openclaw.json (config en otra ruta: $(openclaw config file 2>/dev/null))"
# Permisos: si esto falla DESPUÉS de parar el gateway, el asistente queda caído. Se comprueba aquí, antes de tocar nada.
NPM_LIB="$(npm prefix -g 2>/dev/null)/lib/node_modules"
[ -d "$NPM_LIB" ] && [ -w "$NPM_LIB" ] || fail "el usuario '$(id -un)' no puede escribir en $NPM_LIB (donde vive el paquete openclaw). Ejecuta el script con el usuario dueño de esa carpeta (p. ej. el usuario del servicio). No he cambiado nada."
[ -w "$STATE" ] || fail "el usuario '$(id -un)' no puede escribir en el estado $STATE. No he cambiado nada."
CONFIG_PATH_CHECK="$(openclaw config file 2>/dev/null | tail -1)"
[ -n "$CONFIG_PATH_CHECK" ] && [ -w "$CONFIG_PATH_CHECK" ] || fail "no puedo escribir la config ($CONFIG_PATH_CHECK). No he cambiado nada."
if [ "$NOSVC" = 0 ] && [ "$DRY" = 0 ]; then
  sudo -n true 2>/dev/null || fail "'sudo' pide contraseña o no está disponible para '$(id -un)'; hace falta para parar/arrancar el servicio. No he cambiado nada."
fi
[ -n "$STARTCMD" ] && ! command -v "${STARTCMD%% *}" >/dev/null 2>&1 && fail "el comando de arranque '${STARTCMD%% *}' no existe en el PATH de este usuario. No he cambiado nada."
FREE_MB=$(df -Pm "$HOME" | awk 'NR==2{print $4}'); [ "$FREE_MB" -ge 1500 ] || fail "poco espacio libre en $HOME: ${FREE_MB} MiB (hacen falta ~1500)"
openclaw config validate >/dev/null 2>&1 || fail "tu config actual NO valida (openclaw config validate). Arréglalo antes: no quiero instalar sobre una config rota."
TGZ_LIST="$(tar -tzf "$TGZ" 2>/dev/null)" || fail "el .tgz no se puede leer (¿descarga incompleta?)"
for id in whatsapp amazon-bedrock codex duckduckgo; do
  grep -q "^package/dist/extensions/$id/openclaw.plugin.json$" <<<"$TGZ_LIST" || fail "el paquete no incluye el plugin '$id'"
done
say "el paquete incluye los 4 plugins"
if [ "$NOSVC" = 0 ]; then
  ctl cat "$UNIT" >/dev/null 2>&1 || fail "no encuentro la unidad systemd '$UNIT' ($SCOPE). Usa --service/--user, o --no-service."
  if ctl cat "$UNIT" 2>/dev/null | head -1 | grep -q "/run/systemd/transient/"; then
    TRANSIENT=1; say "la unidad '$UNIT' es TRANSITORIA (creada con systemd-run): desaparece al pararla"
    [ -n "$STARTCMD" ] || fail "como la unidad es transitoria, indica cómo volver a arrancarla: --start-cmd 'claw on'. No he cambiado nada."
  else TRANSIENT=0; fi
fi
[ "$DRY" = 1 ] && say "MODO SIMULACIÓN: nada se modificará"
# En simulación los ficheros auxiliares (parche, drop-in) van a un directorio temporal, no a la copia de seguridad.
if [ "$DRY" = 1 ]; then SCRATCH="$(mktemp -d)"; else SCRATCH=""; fi

# ---------- 2. Copia de seguridad ----------
say "copia de seguridad en $BK"
run "mkdir -p '$BK'"
CONFIG_PATH="$(openclaw config file 2>/dev/null | tail -1)"
run "cp -p '$CONFIG_PATH' '$BK/openclaw.json'"
[ -d "$STATE/credentials" ] && run "tar -czf '$BK/credentials.tgz' -C '$STATE' credentials"
# Estado SQLite: copia consistente si hay sqlite3; si no, se copian los ficheros con el gateway parado (paso 3).
run "echo '$CUR' > '$BK/version-before.txt'"
run "npm ls -g --depth=0 --json > '$BK/npm-global-before.json' 2>/dev/null || true"
run "echo 'tgz=$TGZ' > '$BK/info.txt'; echo 'unit=$UNIT scope=$SCOPE state=$STATE config=$CONFIG_PATH' >> '$BK/info.txt'"
if [ "$NOSVC" = 0 ]; then
  run "{ ctl cat '$UNIT' 2>/dev/null | grep -v -i -E 'token|secret|key|password' ; } > '$BK/unit-before.txt' || true"
fi

# ---------- 3. Parar el gateway ----------
if [ "$NOSVC" = 0 ]; then
  say "parando $UNIT (WhatsApp quedará fuera de línea hasta que termine)"
  run "ctl stop '$UNIT'"
fi
# Copia del estado ya con el gateway parado (consistente).
if [ -d "$STATE" ]; then
  run "tar -czf '$BK/state-minus-npm.tgz' -C '$STATE' --exclude='./npm' --exclude='./logs' --exclude='./tmp' . 2>/dev/null || true"
fi

# ---------- 4. Instalar el paquete ----------
say "instalando el paquete lite"
run "npm install -g '$TGZ' > '$BK/npm-install.log' 2>&1" || fail "npm install falló (ver $BK/npm-install.log). Ejecuta rollback-lite.sh $BK"
[ "$DRY" = 1 ] || say "versión instalada: $(openclaw --version 2>&1 | head -1)"

# ---------- 5. doctor: quitar las copias externas de los plugins ----------
say "openclaw doctor --fix (retira las copias externas que sombrean a los plugins incluidos)"
run "openclaw doctor --fix --non-interactive > '$BK/doctor-fix.log' 2>&1" || say "AVISO: doctor salió con error (ver $BK/doctor-fix.log)"
[ "$DRY" = 1 ] || { grep -i -E "shadow|stale managed|Removed" "$BK/doctor-fix.log" | cut -c1-200 | head -8; }

# ---------- 6. Config: apagar Control UI y sin check de actualizaciones ----------
PATCH="${SCRATCH:-$BK}/patch.json5"
{
  echo '{'
  echo '  "update": { "checkOnStart": false }'
  [ "$KEEPUI" = 1 ] || echo '  , "gateway": { "controlUi": { "enabled": false } }'
  echo '}'
} > "$PATCH" 2>/dev/null
say "parche de config: $(tr -d '\n ' < "$PATCH")"
run "openclaw config patch --file '$PATCH' --dry-run >/dev/null" || fail "el parche de config no valida; no lo aplico"
run "openclaw config patch --file '$PATCH' >/dev/null"
run "openclaw config validate >/dev/null" || fail "la config quedó inválida. Ejecuta rollback-lite.sh $BK"

# ---------- 7. systemd: drop-in con las variables de memoria ----------
if [ "$NOSVC" = 0 ]; then
  EXIST_NODE_OPTS="$(ctl show "$UNIT" -p Environment --value 2>/dev/null | tr ' ' '\n' | sed -n 's/^NODE_OPTIONS=//p' | head -1)"
  case " $EXIST_NODE_OPTS " in *max-semi-space-size*) NODE_OPTS="$EXIST_NODE_OPTS";; *) NODE_OPTS="${EXIST_NODE_OPTS:+$EXIST_NODE_OPTS }--max-semi-space-size=4";; esac
  say "NODE_OPTIONS resultante: $NODE_OPTS"
  if [ "$SCOPE" = system ]; then DROPIN_DIR="/etc/systemd/system/$UNIT.service.d"; SUDO="sudo"; else DROPIN_DIR="$HOME/.config/systemd/user/$UNIT.service.d"; SUDO=""; fi
  DROPIN_TMP="${SCRATCH:-$BK}/pi-lite.conf"
  { echo "[Service]"; echo "Environment=OPENCLAW_NO_RESPAWN=1"; echo "Environment=MALLOC_ARENA_MAX=2"
    echo "Environment=NODE_OPTIONS=$NODE_OPTS"
    echo "Environment=NODE_COMPILE_CACHE=/var/tmp/openclaw-compile-cache"; } > "$DROPIN_TMP" 2>/dev/null
  run "mkdir -p /var/tmp/openclaw-compile-cache"
  run "$SUDO mkdir -p '$DROPIN_DIR' && $SUDO cp '$DROPIN_TMP' '$DROPIN_DIR/pi-lite.conf'"
  run "if [ '$SCOPE' = system ]; then sudo systemctl daemon-reload; else systemctl --user daemon-reload; fi"
fi

# ---------- 8. Arrancar y verificar ----------
if [ "$NOSVC" = 0 ]; then
  if [ -n "$STARTCMD" ]; then say "arrancando con: $STARTCMD"; run "$STARTCMD"; else say "arrancando $UNIT"; run "ctl start '$UNIT'"; fi
  PORT="${OPENCLAW_GATEWAY_PORT:-18789}"
  say "esperando /startupz (hasta 20 min; la primera vez compila su cache)"
  OK=""
  if [ "$DRY" = 0 ]; then
    T0=$SECONDS
    for i in $(seq 1 1200); do
      [ "$(curl -s -o /dev/null -m 2 -w '%{http_code}' "http://127.0.0.1:$PORT/startupz")" = 200 ] && { OK=$((SECONDS-T0)); break; }
      sleep 1
    done
    [ -n "$OK" ] && say "gateway listo en ${OK}s" || fail "el gateway no respondió en 20 min. Revisa: journalctl -u $UNIT. Para volver atrás: rollback-lite.sh $BK"
    MPID="$(ctl show "$UNIT" -p MainPID --value 2>/dev/null)"
    if [ -n "$MPID" ] && [ "$MPID" != 0 ] && [ -r "/proc/$MPID/environ" ]; then
      if tr '\0' '\n' < "/proc/$MPID/environ" 2>/dev/null | grep -q '^MALLOC_ARENA_MAX=2$'; then say "las variables de memoria llegaron al proceso"
      else say "AVISO: las variables del drop-in NO llegaron al proceso (en unidades transitorias puede pasar). Añade al comando systemd-run de tu script: --setenv=MALLOC_ARENA_MAX=2 --setenv=NODE_OPTIONS='$NODE_OPTS' --setenv=OPENCLAW_NO_RESPAWN=1 --setenv=NODE_COMPILE_CACHE=/var/tmp/openclaw-compile-cache"; fi
    else say "no pude leer el entorno del proceso ($MPID) para verificar las variables (¿necesitas sudo?)"; fi
    say "/readyz: $(curl -s -o /dev/null -m 3 -w '%{http_code}' "http://127.0.0.1:$PORT/readyz") (200 = canales listos; 503 puede ser normal unos segundos)"
  fi
fi

[ -n "$SCRATCH" ] && rm -rf "$SCRATCH"
if [ "$DRY" = 1 ]; then
  say "SIMULACIÓN TERMINADA: no se cambió nada. Para instalar de verdad, quita --dry-run."
else
  say "LISTO. Copia de seguridad: $BK"
  say "Para volver atrás:  $HERE/rollback-lite.sh '$BK' --service $UNIT --$SCOPE"
  say "Comprueba que WhatsApp recibe y responde un mensaje de prueba."
fi
