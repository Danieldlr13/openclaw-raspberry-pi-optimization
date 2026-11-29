#!/usr/bin/env bash
# Añade variables de entorno al script que arranca el gateway con systemd-run (por ejemplo /usr/local/bin/claw).
# Inserta líneas `--setenv=VAR=valor \` justo después de la línea con `systemd-run`, con copia de seguridad.
# No hace nada si la variable ya está. Nunca reescribe el resto del script.
#
#   patch-claw.sh <script> [--dry-run]            añade las cuatro variables del lite
#   patch-claw.sh <script> --restore <copia>      restaura una copia
set -u
SCRIPT="${1:-}"; shift || true
DRY=0; RESTORE=""
while [ $# -gt 0 ]; do case "$1" in --dry-run) DRY=1;; --restore) RESTORE="$2"; shift;; *) echo "opción desconocida: $1" >&2; exit 2;; esac; shift; done
[ -f "$SCRIPT" ] || { echo "uso: $0 <script> [--dry-run | --restore <copia>]" >&2; exit 2; }
if [ -n "$RESTORE" ]; then sudo cp -p "$RESTORE" "$SCRIPT" && echo "restaurado $SCRIPT desde $RESTORE"; exit $?; fi

VARS=( "OPENCLAW_NO_RESPAWN=1" "MALLOC_ARENA_MAX=2" "NODE_OPTIONS=--max-semi-space-size=4" "NODE_COMPILE_CACHE=/var/tmp/openclaw-compile-cache" )
N=$(grep -c 'systemd-run' "$SCRIPT"); [ "$N" = 1 ] || { echo "ERROR: esperaba exactamente 1 línea con 'systemd-run' y hay $N. No toco nada." >&2; exit 1; }
LINE=$(grep -n 'systemd-run' "$SCRIPT" | cut -d: -f1)
# La línea de systemd-run debe terminar en barra invertida: el comando continúa en las siguientes.
sed -n "${LINE}p" "$SCRIPT" | grep -q '\\[[:space:]]*$' || { echo "ERROR: la línea $LINE no termina en '\\'; formato inesperado. No toco nada." >&2; exit 1; }
if grep -q -- 'NODE_OPTIONS=' "$SCRIPT"; then echo "AVISO: el script ya define NODE_OPTIONS; revísalo a mano, no lo duplico." >&2; VARS=( "${VARS[@]/NODE_OPTIONS=*/}" ); fi

TMP="$(mktemp)"; ADDF="$(mktemp)"; NADD=0
for v in "${VARS[@]}"; do
  [ -z "$v" ] && continue; name="${v%%=*}"
  grep -q -- "--setenv=$name=" "$SCRIPT" && { echo "ya está: $name"; continue; }
  printf '  --setenv=%s \\\n' "$v" >> "$ADDF"; NADD=$((NADD+1))
done
[ "$NADD" -gt 0 ] || { echo "no hay nada que añadir"; rm -f "$TMP" "$ADDF"; exit 0; }
# Las líneas nuevas se leen de un fichero (awk -v corrompe saltos de línea y barras invertidas).
awk -v n="$LINE" -v f="$ADDF" '{ print } NR==n { while ((getline l < f) > 0) print l }' "$SCRIPT" > "$TMP"
rm -f "$ADDF"
# Verificación ESTRUCTURAL (bash -n solo mira sintaxis y no detecta un parche mal formado):
bash -n "$TMP" || { echo "ERROR: el script resultante no tiene sintaxis válida. No lo aplico." >&2; rm -f "$TMP"; exit 1; }
[ "$(wc -l < "$TMP")" -eq $(( $(wc -l < "$SCRIPT") + NADD )) ] || { echo "ERROR: el número de líneas no cuadra. No lo aplico." >&2; rm -f "$TMP"; exit 1; }
[ "$(diff "$SCRIPT" "$TMP" | grep -c '^<')" = 0 ] || { echo "ERROR: el parche modificaría líneas existentes (solo debe añadir). No lo aplico." >&2; rm -f "$TMP"; exit 1; }
[ "$(diff "$SCRIPT" "$TMP" | grep '^>' | grep -vc '^> *--setenv=[A-Za-z_]*=.* \\$')" = 0 ] || { echo "ERROR: alguna línea añadida no tiene el formato esperado. No lo aplico." >&2; rm -f "$TMP"; exit 1; }
echo "--- cambio propuesto ---"; diff -u "$SCRIPT" "$TMP" | sed 's/^/  /'
[ "$DRY" = 1 ] && { echo "(simulación: no se cambió nada)"; rm -f "$TMP"; exit 0; }
BK="$SCRIPT.bak-pi-lite-$(date +%Y%m%d-%H%M%S)"; sudo cp -p "$SCRIPT" "$BK" && sudo cp "$TMP" "$SCRIPT" && rm -f "$TMP"
echo "aplicado. Copia: $BK   |   Para volver: $0 $SCRIPT --restore $BK"
