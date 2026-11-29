#!/usr/bin/env bash
# Reproduce la Pi: oficial 2026.11.10 + plugins externos corriendo como UNIDAD TRANSITORIA (systemd-run, como `claw on`).
# Prueba install-lite.sh con --start-cmd (parada real -> instalación -> rearranque) y rollback-lite.sh.
# Uso: ci-systemd-test.sh <lite.tgz> <salida>      (requiere sudo sin contraseña y systemd)
set -u
LITE="$(readlink -f "$1")"; OUT="$2"; mkdir -p "$OUT"; OUT="$(readlink -f "$OUT")"
ME="$(id -un)"; export HOME="$OUT/home"; mkdir -p "$HOME"; export OPENCLAW_STATE_DIR="$HOME/.openclaw"
export NPM_CONFIG_PREFIX="$OUT/prefix"; export PATH="$NPM_CONFIG_PREFIX/bin:$PATH"
HERE="$(cd "$(dirname "$0")" && pwd)"; FAIL=0; LOG="$OUT/test.log"; PORT=18789; UNIT=openclaw-gw
say()   { echo "[systemd-test] $*" | tee -a "$LOG"; }
check() { if eval "$2"; then say "  OK   $1"; else say "  FALLO $1"; FAIL=$((FAIL+1)); fi; }
waitready() { for i in $(seq 1 300); do [ "$(curl -s -o /dev/null -m 2 -w '%{http_code}' http://127.0.0.1:$PORT/startupz)" = 200 ] && return 0; sleep 1; done; return 1; }

say "systemd: $(systemctl --version | head -1) | usuario: $ME | sudo: $(sudo -n true 2>&1 && echo ok || echo NO)"
npm install -g openclaw@2026.11.10 >"$OUT/official.log" 2>&1 || { say "FALLO instalar oficial"; exit 10; }
mkdir -p "$OPENCLAW_STATE_DIR/credentials/whatsapp/default"; echo '{"fake":1}' > "$OPENCLAW_STATE_DIR/credentials/whatsapp/default/creds.json"
cat >"$OPENCLAW_STATE_DIR/openclaw.json" <<'JSON'
{ "gateway": { "mode": "local", "bind": "loopback", "port": 18789, "auth": { "mode": "token", "token": "ci-systemd-token" } },
  "channels": { "whatsapp": { "enabled": true } },
  "plugins": { "entries": { "whatsapp": { "enabled": true }, "duckduckgo": { "enabled": true }, "codex": { "enabled": true },
    "amazon-bedrock": { "enabled": true, "config": { "discovery": { "enabled": false } } } } } }
JSON
for p in whatsapp amazon-bedrock-provider codex duckduckgo-plugin; do openclaw plugins install "npm:@openclaw/$p@2026.11.10" --acknowledge-install-policy-warning >>"$OUT/ext.log" 2>&1; done

# "claw on" simulado: unidad TRANSITORIA, usuario no root, solo PATH/HOME como variables (igual que la Pi del usuario).
CLAW="$OUT/claw"
cat >"$CLAW" <<CLAWEOF
#!/usr/bin/env bash
case "\$1" in
  on)  sudo systemd-run --unit=$UNIT --uid=$ME --gid=$(id -gn) --property=WorkingDirectory=$HOME \\
         --setenv=PATH=$PATH --setenv=HOME=$HOME --setenv=OPENCLAW_STATE_DIR=$OPENCLAW_STATE_DIR \\
         $NPM_CONFIG_PREFIX/bin/openclaw gateway ;;
  off) sudo systemctl stop $UNIT ;;
esac
CLAWEOF
chmod +x "$CLAW"

say "== 1. Arrancar como la Pi (claw on) =="
bash "$CLAW" on >"$OUT/claw-on.log" 2>&1; say "  claw on exit=$?"
check "arranca (startupz 200)" 'waitready'
check "la unidad es transitoria" 'systemctl cat '$UNIT' 2>/dev/null | head -1 | grep -q /run/systemd/transient/'
OLD_PID="$(systemctl show $UNIT -p MainPID --value)"; say "  MainPID oficial: $OLD_PID"

say "== 2. Sin --start-cmd el instalador debe negarse y NO cambiar nada =="
export PI_LITE_BACKUPS="$OUT/backups"
bash "$HERE/install-lite.sh" "$LITE" --service $UNIT --system >"$OUT/install-nostart.log" 2>&1; RC=$?; say "  exit=$RC"; tail -3 "$OUT/install-nostart.log" | sed 's/^/    /' | tee -a "$LOG"
check "se negó (exit distinto de 0)" '[ "$RC" != 0 ]'
check "el gateway oficial SIGUE corriendo (no se paró)" 'systemctl is-active '$UNIT' >/dev/null 2>&1 && [ "$(systemctl show '$UNIT' -p MainPID --value)" = "$OLD_PID" ]'

say "== 3. Instalación real con --start-cmd =="
bash "$HERE/install-lite.sh" "$LITE" --service $UNIT --system --start-cmd "bash $CLAW on" >"$OUT/install.log" 2>&1; RC=$?; say "  exit=$RC"; grep -E "TRANSITORIA|NODE_OPTIONS|arrancando|listo en|variables|AVISO|ERROR|/readyz" "$OUT/install.log" | sed 's/^/    /' | tee -a "$LOG"
check "install-lite terminó bien" '[ "$RC" = 0 ]'
check "el gateway está corriendo tras la instalación" 'systemctl is-active '$UNIT' >/dev/null 2>&1'
NEW_PID="$(systemctl show $UNIT -p MainPID --value)"; check "es un proceso nuevo" '[ -n "$NEW_PID" ] && [ "$NEW_PID" != "$OLD_PID" ]'
check "sirve el lite (whatsapp dentro de dist)" '[ -f "$NPM_CONFIG_PREFIX/lib/node_modules/openclaw/dist/extensions/whatsapp/openclaw.plugin.json" ]'
say "  ¿llegaron las variables del drop-in a la unidad transitoria? (dato que no sabíamos)"
ENVTXT="$(sudo cat /proc/$NEW_PID/environ 2>/dev/null | tr '\0' '\n' | grep -E '^(MALLOC_ARENA_MAX|NODE_OPTIONS|OPENCLAW_NO_RESPAWN|NODE_COMPILE_CACHE)=')"; echo "$ENVTXT" | sed 's/^/      /' | tee -a "$LOG"
check "MALLOC_ARENA_MAX=2 llegó al proceso" 'grep -q "^MALLOC_ARENA_MAX=2$" <<<"$ENVTXT"'
check "NODE_OPTIONS con semi-space llegó" 'grep -q "max-semi-space-size=4" <<<"$ENVTXT"'
say "  RSS del proceso: $(( $(awk '/^VmRSS:/{print $2}' /proc/$NEW_PID/status 2>/dev/null || echo 0) / 1024 )) MiB"
check "Control UI apagado (GET / = 404)" '[ "$(curl -s -o /dev/null -m 3 -w "%{http_code}" http://127.0.0.1:$PORT/)" = 404 ]'

say "== 4. Vuelta atrás con --start-cmd =="
BKDIR="$(ls -d "$PI_LITE_BACKUPS"/* | tail -1)"
bash "$HERE/rollback-lite.sh" "$BKDIR" --service $UNIT --system --start-cmd "bash $CLAW on" >"$OUT/rollback.log" 2>&1; RC=$?; say "  exit=$RC"; tail -6 "$OUT/rollback.log" | sed 's/^/    /' | tee -a "$LOG"
check "rollback terminó bien" '[ "$RC" = 0 ]'
check "el gateway oficial vuelve a estar activo" 'waitready'
check "ya no está whatsapp dentro de dist" '[ ! -f "$NPM_CONFIG_PREFIX/lib/node_modules/openclaw/dist/extensions/whatsapp/openclaw.plugin.json" ]'
check "el drop-in del lite se retiró" '[ ! -f /etc/systemd/system/'$UNIT'.service.d/pi-lite.conf ]'
bash "$CLAW" off >/dev/null 2>&1
say "== RESULTADO: $FAIL comprobaciones fallidas =="; exit $FAIL
