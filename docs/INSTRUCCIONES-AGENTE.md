# Instrucciones para el agente que opera la Raspberry Pi

Objetivo: instalar la versión **lite** de OpenClaw 2026.11.10 (los plugins whatsapp, amazon-bedrock, codex y duckduckgo
vienen DENTRO del paquete) para que el gateway arranque mucho más rápido y use menos memoria. Hay copia de seguridad y
vuelta atrás. **Nada de esto se ha probado con cuentas reales de WhatsApp, Codex o Bedrock**: solo en CI con
credenciales simuladas. El primer mensaje real de WhatsApp lo confirma.

## Reglas (no las saltes)
1. **Lee cada script antes de ejecutarlo** y resume al usuario qué hace. No ejecutes nada que no hayas leído.
2. **No cambies nada hasta que el usuario diga "adelante"** en el paso 6. Los pasos 1 a 5 son de solo lectura.
3. **Nunca imprimas ni envíes claves, tokens ni contenido de `~/.openclaw/credentials`.** Al reportar, enmascara
   cualquier valor sensible con `XXX`.
4. Si algo falla o no coincide con lo esperado: **para y avisa al usuario**. No improvises arreglos ni repitas a ciegas.
5. No toques el repositorio oficial de OpenClaw, ni otros servicios, ni otros archivos de la Pi.
6. El asistente (WhatsApp) quedará **caído durante la instalación** (se estiman 20 a 30 minutos la primera vez). Confirma
   con el usuario que es buen momento.

## Paso 1. Reconocimiento (solo lectura)
Averigua y anota:
```bash
id -un; sudo -n true && echo "sudo sin contraseña: SI" || echo "sudo sin contraseña: NO"
openclaw --version                         # debe decir 2026.11.10 (6ea542f)
node --version                             # debe ser v24.x
uname -m                                   # aarch64
ls -ld /home/openclaw/node/lib/node_modules /home/openclaw/.openclaw
df -h /home | tail -1                      # al menos 2 GB libres
systemctl cat openclaw-gw | head -1        # debe empezar por: # /run/systemd/transient/openclaw-gw.service
cat /usr/local/bin/claw | head -40         # lee cómo se arranca (claw on / claw off)
```
**El usuario con el que ejecutes el instalador** debe poder escribir en `/home/openclaw/node/lib/node_modules` y en
`/home/openclaw/.openclaw`, y tener `sudo` sin contraseña. Normalmente es el usuario `openclaw` (si no tiene sudo, o el
usuario con sudo no es dueño de esas carpetas, **para y pregunta al usuario**). El PATH debe incluir
`/home/openclaw/node/bin`.

## Paso 2. Obtener los archivos
Releases de `https://github.com/Danieldlr13/openclaw-lite` (repositorio PRIVADO), etiqueta `lite-2026.11.10-1`. Tres archivos:
- `openclaw-2026.11.10-lite-linux-arm64.tgz` (paquete, ~113 MiB)
- `openclaw-lite-scripts.tgz` (scripts de instalación)
- `SHA256SUMS`

Si no tienes acceso al repo privado, **pide al usuario** que los descargue desde el navegador (GitHub, pestaña Releases) y
los copie a la Pi (por ejemplo con `scp`) a una carpeta como `~/lite/`. No pidas ni guardes tokens de GitHub en el chat.

## Paso 3. Verificar integridad
```bash
cd ~/lite && sha256sum -c SHA256SUMS      # los dos .tgz deben decir OK
tar -xzf openclaw-lite-scripts.tgz        # crea scripts/pi-lite y deploy/pi-lite
```
Si alguna suma no coincide: **para**, la descarga está corrupta.

## Paso 4. Leer los scripts
Lee y resume al usuario: `scripts/pi-lite/install-lite.sh` y `scripts/pi-lite/rollback-lite.sh`. Debes poder explicar:
qué copias de seguridad crea y dónde, qué comandos de `systemctl`/`sudo` ejecuta, qué cambios hace en la config
(`gateway.controlUi.enabled=false` y `update.checkOnStart=false`) y que añade un archivo en
`/etc/systemd/system/openclaw-gw.service.d/pi-lite.conf` con variables de entorno.

## Paso 5. Simulación (no cambia nada)
```bash
export PATH=/home/openclaw/node/bin:$PATH
bash scripts/pi-lite/install-lite.sh openclaw-2026.11.10-lite-linux-arm64.tgz \
  --service openclaw-gw --system --start-cmd 'claw on' --dry-run
```
Debe terminar con "SIMULACIÓN TERMINADA: no se cambió nada". Cualquier `ERROR` o `AVISO` serio: **para y reporta** al usuario
con el texto exacto. Comprueba también que no hay otro `openclaw-gateway` corriendo aparte del servicio.

## Paso 6. Instalación real (solo con el "adelante" explícito del usuario)
```bash
export PATH=/home/openclaw/node/bin:$PATH
bash scripts/pi-lite/install-lite.sh openclaw-2026.11.10-lite-linux-arm64.tgz \
  --service openclaw-gw --system --start-cmd 'claw on' 2>&1 | tee ~/lite/install.out
```
- Lo hace en este orden: comprobaciones, copia de seguridad (`~/pi-lite-backups/<fecha>/`), parada del gateway,
  `npm install -g`, `openclaw doctor --fix --non-interactive`, parche de config, drop-in de systemd, arranque con `claw on`, verificación.
- Puede tardar mucho. **No lo interrumpas.** Déjalo correr y avisa al usuario de que sigue. Si pasan más de 40 minutos sin
  salida nueva, revisa `journalctl -u openclaw-gw --no-pager | tail -40` y reporta; no lo mates sin preguntar.
- **Anota la ruta de la copia de seguridad** que imprime al final: es lo que necesita la vuelta atrás.

## Paso 7. Verificar (solo lectura)
```bash
openclaw --version                                          # sigue siendo 2026.11.10
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:18789/startupz    # 200
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:18789/readyz      # 200 (503 unos segundos es normal)
ps -eo pid,rss,args --sort=-rss | head -5
journalctl -u openclaw-gw --no-pager | grep -E "startup phase: plugins.runtime-post-bind|http server listening|Listening for WhatsApp" | tail -6
journalctl -u openclaw-gw --no-pager | grep -E "plugins.gateway-load.plugin.(whatsapp|amazon-bedrock|codex|duckduckgo)" | sed -E 's/.*plugin\.([a-z-]+) .*modulePreparationMs=([0-9.]+).*/\1 modulePreparationMs=\2/' | tail -8
```
**Qué esperamos ver** (hoy, antes del cambio: `plugins.runtime-post-bind` = 279475 ms; `http server listening` a los 429 s;
`modulePreparationMs`: whatsapp 185 s, bedrock 263 s, codex 60 s, duckduckgo 57 s):
- `modulePreparationMs` de los cuatro plugins **cerca de 0** (décimas de milisegundo).
- `plugins.runtime-post-bind` de **segundos**, no de cientos.
- Un aviso en el instalador sobre "las variables de memoria llegaron al proceso" (OK). Si dice que NO llegaron, repórtalo.
**Si `plugins.runtime-post-bind` sigue en cientos de segundos, la hipótesis falló: avisa al usuario antes de seguir.**

Pide al usuario que **envíe un mensaje de prueba por WhatsApp** al asistente y confirme que responde. Pide también que
pruebe una respuesta que use OpenAI/Codex. Eso es lo único que CI no pudo comprobar.

## Paso 8. Informe al usuario
Entrega: versión instalada; hora de inicio y hora en que el gateway quedó listo; los tiempos `modulePreparationMs`; el valor de
`plugins.runtime-post-bind`; memoria (`rss`) del proceso `openclaw-gateway`; ruta de la copia de seguridad; y los avisos que haya habido.
**Sin claves ni datos sensibles.**

## Vuelta atrás (si algo falla o el usuario lo pide)
```bash
export PATH=/home/openclaw/node/bin:$PATH
bash scripts/pi-lite/rollback-lite.sh ~/pi-lite-backups/<FECHA-DE-LA-COPIA> \
  --service openclaw-gw --system --start-cmd 'claw on'
```
Reinstala el paquete oficial 2026.11.10, restaura `openclaw.json` y las credenciales, quita el drop-in y reinstala los plugins
externos (de nuevo a 2026.11.10). El arranque volverá a tardar sus ~8 minutos. Si el estado (sesiones, bases SQLite) se
hubiera dañado, añade `--restore-state` (perderás lo ocurrido desde la copia): **pregunta antes**.

## Qué NO hacer
- No ejecutes `openclaw plugins uninstall` sobre whatsapp u otros: borra `channels.whatsapp` de la config.
- No borres `~/.openclaw/credentials` ni `~/.openclaw/npm` a mano.
- No actives `openclaw update` ni reinstales el paquete oficial por tu cuenta: deshace el lite.
- No reinicies el gateway repetidamente para "probar": cada arranque en frío cuesta minutos.
