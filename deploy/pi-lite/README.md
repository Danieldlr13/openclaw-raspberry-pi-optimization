# pi-lite: OpenClaw gateway para Raspberry Pi 4 (4 GB)

Objetivo: gateway con **WhatsApp + OpenAI + fallback a Bedrock**, con menos RAM y arranque rápido
(hoy: ~3 GB y 5 a 10 minutos hasta quedar listo).

Principio: **medir, cambiar una cosa, medir otra vez**. Los cambios son parches de configuración y un
drop-in de systemd. No se borra código fuente, así que se puede seguir actualizando desde upstream.

## Datos reales de la Pi (2026-11-29, OpenClaw 2026.11.10, Node 24.22.3, aarch64, 4 GB)

Medidos por el usuario en su Pi, con su configuración actual (14 plugins cargados al arrancar):

| Dato | Valor |
| --- | --- |
| Proceso `openclaw-gateway` (RSS) | ~1995 MiB (2.043.440 KiB) |
| Workers y otros procesos de OpenClaw | 55 a 77 MiB cada uno |
| Proceso de Codex en reposo | No aparece entre los 8 mayores: arranca al usarlo |
| Memoria del sistema | 3795 MiB totales, 2551 usados, 1244 disponibles, 334 en swap |
| Arranque hasta "http server listening" | 429 s (7 min 9 s) |
| Arranque hasta "WhatsApp escuchando" | ~517 s (8 min 37 s) |
| `plugins.runtime-post-bind` (carga de módulos de los plugins) | **279 s, 65 % del tiempo hasta escuchar** |
| Tras escuchar: `sidecars.model-runtime` / `plugin-services` / `channels` | 23 s / 42 s / 42 s |
| Dentro de `plugin-services` | device-pair 11,8 s; memory-core dreaming 8,5 s; deep-research 4,7 s; browser 2,2 s |
| Avisos de liveness tras arrancar | CPU y bucle de eventos saturados (P99 de 305 a 719 ms) |

Plugins con `enabled: true` en su config: `whatsapp`, `duckduckgo`, `codex`, `amazon-bedrock`.
Cargados al arrancar sin que él los pidiera (por defecto): `browser`, `cua-computer`, `deep-research`,
`device-pair`, `file-transfer`, `github`, entre otros.

### Carga por plugin (medida por el usuario en sus últimos 3 arranques)

`modulePreparationMs` es el tiempo de `loadPluginModule.prepare()` (`src/plugins/loader-module-runtime.ts:234`):
captura asíncrona del código del plugin y de sus dependencias, en un worker
(`src/plugins/plugin-generation-worker.ts`), antes de evaluar el módulo. Los plugins se preparan **en paralelo**,
por eso sus tiempos totales terminan casi iguales: el arranque dura lo que dura el más lento.

| Plugin | Preparación del módulo (arranque 1 / 2 / 3) | Nota |
| --- | --- | --- |
| `amazon-bedrock` | solo en el 3.º: 263 s | El más lento del último arranque |
| `whatsapp` | 180 s / 204 s / 185 s | Más 5,5 s de registro |
| `codex` | 33 s / 67 s / 60 s | |
| `duckduckgo` | 29 s / 63 s / 57 s | |
| `memory-core` | 4,2 s / 3,9 s / 5,0 s | |
| `openai` | 0,5 ms | Va dentro del paquete principal |
| `xai` (arranques 1 y 2) | 1 ms de preparación, pero 180 a 204 s de `loadMs` | Espera a los demás; ya está deshabilitado |

Tiempo hasta escuchar en esos tres arranques (`loadAndRegister` del más lento): ~188 s, ~212 s y ~272 s. Crece.

Lectura (hipótesis razonada, **no probada**):

- **Corrección:** una versión anterior de este README decía que podar plugins por defecto atacaría el 65 % del
  arranque. Los datos dicen otra cosa: `browser`, `cua-computer`, `deep-research`, `device-pair`, `file-transfer` y
  `github` no aparecen entre las cargas de ≥250 ms. El tiempo está en los plugins que el usuario necesita
  (`whatsapp`, `amazon-bedrock`, `codex`, `duckduckgo`). Podar ayuda a la memoria y a los servicios posteriores,
  no al grueso del arranque.
- `openai` se prepara en 0,5 ms y los otros no. El paquete publicado excluye de `dist/` a `whatsapp`,
  `amazon-bedrock`, `codex` y otros (`package.json`, "files"); se instalan como paquetes npm aparte en
  `~/.openclaw/npm/projects/` (`docs/plugins/dependency-resolution.md`). Esos son los lentos. Hipótesis: la captura
  de su código y de sus dependencias (por ejemplo `@aws-sdk/*`, con muchísimos archivos) se rehace en cada arranque
  y es lenta en la Pi. No he verificado si se rehace ni qué la hace lenta (disco o CPU).
- Faltan por explicar ~130 s entre el segundo 18 y el 148, y por qué el arranque crece de 188 s a 272 s.

### Por qué `openai` es instantáneo y los demás no (verificado en código)

- `extensions/{whatsapp,amazon-bedrock,duckduckgo}/package.json` llevan `openclaw.build.bundledDist: false`, y
  `codex` se construye pero la raíz lo excluye (`package.json`, "files": `!dist/extensions/<id>/**`). Los cuatro se
  instalan como paquetes npm aparte (`@openclaw/whatsapp`, `@openclaw/amazon-bedrock-provider`, `@openclaw/codex`,
  `@openclaw/duckduckgo-plugin`). `openai` no tiene `install` y va dentro de `dist/`.
- En `loader-module-runtime.ts` (`prepare`), un plugin `bundled` sale casi sin trabajo o captura solo archivos
  `*-operation-api.*`; uno externo captura **toda su raíz con dependencias** vía `preparePluginGenerationArtifact`,
  en el directorio de estado (`plugin-source-capture-context.ts`, `placement: "state"`). Con la tarjeta SD, ese
  directorio está en la SD.
- El índice de plugins instalados guarda un `sourceSnapshot` por plugin (`installed-plugin-index-source-snapshots.ts`).
  No he podido comprobar si el arranque lo usa para evitar la recaptura, ni por qué no lo haría en esta instalación.

Opción "lite" (no construida): empaquetar esos cuatro plugins dentro de `dist/` como `openai`. Requiere quitar
`bundledDist: false`, quitar sus exclusiones en `package.json` y comprobar que sus dependencias (Baileys, AWS SDK,
`@openai/codex`) quedan resolubles. Hay que **compilar y medir** para saber si funciona; aquí no se puede compilar.

### Camino oficial para incluir esos plugins en el paquete (verificado leyendo el código de v2026.11.10)

OpenClaw ya soporta empaquetar plugins externos dentro de la instalación:

- `scripts/package-openclaw-for-docker.mjs --bundle-plugin <id> ...` construye el paquete y deja el runtime de los
  plugins elegidos en `dist/extensions/<id>`, con sus dependencias y parches (`docs/install/docker.md`,
  "Source-built images with selected plugins"; `scripts/package-openclaw-for-docker.mts`).
- `scripts/lib/package-bundled-plugins.mts:36-41`: `--bundle-plugin` **exige** un plugin excluido del paquete
  principal. Es exactamente nuestro caso: `whatsapp`, `amazon-bedrock`, `codex` y `duckduckgo`.
- También existe `OPENCLAW_EXTENSIONS=<ids>` para construir imágenes Docker con esa selección.

Eso significa que la versión lite **no requiere inventar un empaquetado**: es una opción soportada.

Riesgos abiertos (no verificados):

1. Los plugins ya están instalados como externos en `~/.openclaw/npm/projects/` y tienen registros de instalación.
   No sé qué pasa si el mismo id existe también como incluido en el paquete (conflicto, o cuál gana).
2. `openclaw update` reinstalaría el paquete oficial y desharía la versión lite. Hay que desactivar las
   actualizaciones automáticas (`update.checkOnStart: false`, parche `iter4`).
3. Que "incluido" elimine de verdad los 57 s fijos y los ~30 ms por archivo es una inferencia a partir de
   `openai` (0,5 ms). Se comprueba midiendo `modulePreparationMs` en el paquete construido.
4. Coste de compilar y tiempo de Actions: sin estimar.

Regla: nada se instala en la Pi hasta que el paquete construido pase estas comprobaciones en CI (ARM64).

Servicio: unidad de **sistema** `openclaw-gw`, proceso con el usuario `openclaw` (no la unidad de usuario
estándar). Ver el drop-in en `systemd/pi-lite.conf`.

## Ciclo de trabajo en la Pi (sin necesidad de CI)

Después de cada cambio, reinicia y pega la salida de **un solo comando** (revísala antes por si hay datos
sensibles):

```bash
scripts/pi-lite/startup-report.sh openclaw-gw
```

Resume el último arranque: fases más lentas, carga por plugin, tiempo hasta HTTP y hasta WhatsApp, avisos de
CPU, memoria del proceso y sus flags de Node.

## Qué está verificado y qué no

Verificado leyendo el código (rutas en el repo):

| Hecho | Dónde |
| --- | --- |
| Una `plugins.allow` no vacía desactiva los plugins `enabledByDefault` que no estén en la lista | `src/plugins/config-activation-shared.ts`, comprobación "not in allowlist" antes de la rama `enabledByDefault` |
| Un plugin desactivado se marca y se omite sin cargar su módulo | `src/plugins/loader-runtime-candidate.ts:229-238` |
| Bedrock solo hace discovery de modelos al arrancar si hay credenciales AWS en variables de entorno o `discovery.enabled=true` | `extensions/amazon-bedrock/discovery.ts:409-427` |
| `config patch` mezcla objetos, reemplaza arreglos y borra con `null` | `docs/cli/config.md`, sección "config patch" |
| El instalador escribe `--max-old-space-size` como argumento del servicio; en una Pi de 4 GB la fórmula da 2048 MiB | `src/daemon/gateway-heap.ts:59-84, 142-148` |
| Varios pasos de arranque pueden esperar hasta 5 minutos (bloqueo de estado, mantenimiento offline) | `docs/gateway/gateway-lock.md` |

**No medido** (este entorno no tiene red hacia npm ni una Pi): la causa real de los 5 a 10 minutos,
cuánta RAM ahorra cada iteración y si el cuello de botella son las esperas, la compilación de módulos,
el swap o la carga de plugins. Las iteraciones son hipótesis ordenadas; los números los da `bench.sh`.

Las herramientas (`bench.sh`, `analyze-trace.mjs`, `apply-iteration.sh`) se probaron contra un gateway
y un CLI simulados, no contra OpenClaw real.

## Cómo medir

```bash
sudo systemctl stop openclaw-gw                       # evita competir por el puerto y el lock
sudo -u openclaw -H scripts/pi-lite/bench.sh baseline  # con el usuario del servicio; etiqueta libre
```

Deja en `~/pi-lite-bench/<fecha>-<etiqueta>/`:

- `summary.txt`: tiempo hasta `/healthz`, `/startupz` y `/readyz`; RSS pico; swap pico; fases más lentas;
  fases que más RAM añaden; líneas de log que mencionan esperas o bloqueos.
- `gateway.log` y `samples.csv`: datos crudos.

Si `summary.txt` muestra una línea tipo "waiting ... up to five minutes", esa espera es el cuello de botella
y ninguna iteración de plugins la arreglará: habría que mirar qué proceso retiene el lock.

## Iteraciones (en este orden, una por una)

Después de cada una: `scripts/pi-lite/bench.sh iterN` y comparar `summary.txt`.
Si algo empeora o se rompe, `apply-iteration.sh --restore <copia>` (la copia se crea al aplicar).

| # | Qué hace | Cómo | Riesgo |
| --- | --- | --- | --- |
| 0 | Línea base | `bench.sh baseline` | Ninguno |
| 1 | Cache de compilación + sin respawn | Instalar `systemd/pi-lite.conf`. Para probar en `bench.sh`: `export NODE_COMPILE_CACHE=/var/tmp/openclaw-compile-cache OPENCLAW_NO_RESPAWN=1`. **Mide el segundo arranque**: el primero llena la cache. | Bajo |
| 2 | Solo cargar WhatsApp, OpenAI, Bedrock, Codex y memory-core | `scripts/pi-lite/apply-iteration.sh deploy/pi-lite/patches/iter2-plugin-allowlist.json5 --apply` | Medio: se apaga todo plugin que no esté en la lista, aunque lo hayas habilitado tú (ver sección "Antes de aplicar la iteración 2") |
| 3 | Sin discovery de modelos Bedrock al arrancar | `deploy/pi-lite/patches/iter3-bedrock-discovery-off.json5` (mismo comando) | Medio: el fallback debe estar con id explícito; comprueba con `openclaw config validate` y `openclaw models list` |
| 4 | Sin comprobación de actualización al arrancar | `deploy/pi-lite/patches/iter4-no-update-check.json5` (mismo comando) | Bajo: no se actualiza solo |
| 5 | ~~Sin plugin de memoria~~ | **Descartada**: usas la memoria a largo plazo | — |
| 6 | Tope de heap de Node | En `bench.sh`: `NODE_OPTIONS=--max-old-space-size=1024 scripts/pi-lite/bench.sh heap1024` (probar 1024 y 1536) | Medio: los workers no heredan ese tope (`worker-heap-flag.mjs`). Hacerlo permanente requiere decidir cómo, porque el servicio ya lleva el flag como argumento |

Los números del paso 6 solo valen si el RSS final baja sin que suba el swap.

## Codex (confirmado: usas ChatGPT/Codex)

El plugin `codex` es un "Codex app-server harness" (`extensions/codex/openclaw.plugin.json`). Depende de
`@openai/codex` y de un paquete nativo por plataforma (`@openai/codex-linux-arm64` en una Pi). Por eso la lista de
plugins permitidos lo incluye. Con ChatGPT/Codex, OpenClaw lanza ese binario como proceso hijo, así que parte de
la memoria que ves puede no ser del gateway. **Hipótesis, no medida**: `bench.sh` imprime el RSS de cada proceso
del árbol (sección "Procesos del árbol") para comprobarlo.

Si usas el endpoint Mantle de Bedrock, añade también `amazon-bedrock-mantle` a `plugins.allow`.

## Memoria a largo plazo (la usas: se conserva)

Son archivos Markdown en el workspace del agente (`~/.openclaw/workspace`): `MEMORY.md` (hechos y decisiones
duraderos), `USER.md` (tus preferencias) y notas diarias en `memory/`. El plugin `memory-core` añade las
herramientas `memory_search` y `memory_get` y el proceso de "dreaming" que destila las notas diarias.

`memory-core` es el dueño por defecto del slot de memoria (`src/plugins/slots.ts:73-77`) y ese slot se activa
antes de la comprobación de allowlist, así que sobreviviría aunque no estuviera listado. Aun así va en la lista
de forma explícita para que una versión futura de upstream no lo apague en silencio.

## Antes de aplicar la iteración 2

Una `plugins.allow` no vacía **apaga todo plugin que no esté en la lista, incluso uno que tengas con
`enabled: true`** (`src/plugins/config-activation-shared.ts`: la comprobación "not in allowlist" va antes de la
rama de habilitado explícito). Solo se libran los canales bundled y los slots de memoria y de motor de contexto.

`apply-iteration.sh` imprime tu sección `plugins` actual antes de simular. Mira ahí si tienes entradas como:

- `active-memory` ("Remember across conversations", no está activado por defecto, pero tú pudiste habilitarlo)
- `memory-wiki`, `memory-lancedb`, `knowledge`

Si alguna está habilitada y la usas, añádela a `plugins.allow` en el parche antes de aplicarlo.

## Qué no se ha tocado

- El almacén de credenciales (perfiles de autenticación, SQLite): es código sensible y el proyecto exige
  migraciones de `doctor` ante cualquier cambio de formato.
- El código fuente de `src/` y `extensions/`.
