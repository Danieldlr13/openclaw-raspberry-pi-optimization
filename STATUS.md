# Estado

Meta: paquete lite de OpenClaw v2026.11.10 con whatsapp, amazon-bedrock, codex y duckduckgo incluidos, validado en CI
(ARM64) antes de tocar la Pi. Cada iteración se registra abajo.

## Iteraciones

| # | Qué se probó | Resultado |
| --- | --- | --- |
| 1 | Primera construcción con `--bundle-plugin` x4 | **Compila y empaqueta** en ~13 min (run 46252724998), 113 MiB. Aún sin probar que funcione. El sandbox no puede descargar artefactos: toda prueba va en CI |
| 2 | Prueba A/B en CI (run 46254068620): A = lite solo, B = lite + los 4 plugins instalados como externos desde npm (reproduce la Pi) | **Hipótesis confirmada en CI.** A: `modulePreparationMs` de whatsapp/codex/duckduckgo = 0,1 ms (en la Pi: 185 s / 60 s / 57 s). B: la copia externa gana a la incluida y reaparece la captura lenta (codex 6,4 s, whatsapp 5,4 s; arranque 31 s frente a 16 s en A). El runner es más rápido que la Pi y no tiene SD: los tiempos absolutos no se extrapolan; la diferencia estructural sí |

| 3 | Escenario C (run 46255640735): lite + 4 externos + `openclaw doctor --fix --non-interactive`, con credenciales de WhatsApp **simuladas** y config con `channels.whatsapp` | **Funciona.** doctor detecta "Managed npm plugin packages shadow bundled plugins" y los quita ("Removed stale managed install record..."). Credenciales: huella idéntica antes/después. Config `channels.whatsapp` y `plugins.entries.whatsapp.enabled`: sin cambios. Arranque 17 s, `modulePreparationMs` 0,1 ms (como el escenario A). Las carpetas de `npm/projects` quedan en disco pero no se cargan |

| 4 | Laboratorio de memoria en CI (mem-lab, runs 46257985850 y 46258498429), una palanca a la vez sobre el mismo paquete, medido a 5/30/90/180/300/600 s | Ver tabla de abajo. Resumen: Control UI apagado -197 MiB; `MALLOC_ARENA_MAX=2` -74 MiB; `--max-semi-space-size=4` no baja el reposo pero **recorta el pico de arranque ~420 MiB**; combinadas: reposo 998 -> 732 MiB (-27 %), pico 1863 -> 1090 MiB (-41 %). `update.checkOnStart`, `skills.load.watch`, `diagnostics.enabled`, `cron.enabled` y `--max-old-space-size=1024`: **sin efecto medible** |

## Hallazgos que fijan el procedimiento de instalación en la Pi

1. Instalar solo el paquete lite **no basta**: las copias externas registradas siguen ganando (verificado en B).
2. No usar `openclaw plugins uninstall whatsapp`: según el código borra `channels.whatsapp` y `plugins.entries.whatsapp` de la config.
   Las credenciales de WhatsApp viven en `<stateDir>/credentials/whatsapp/<cuenta>` y no dependen del origen del plugin.
3. Hay que probar en CI si `openclaw doctor --fix` limpia las copias externas sin perder config ni credenciales.

## Memoria en reposo (MiB de RSS del gateway, CI aarch64 de 2 núcleos, sin tráfico, 1 muestra por variante)

| Variante | 30 s | 180 s | 600 s | Pico | Hilos |
| --- | --- | --- | --- | --- | --- |
| base | 1590 | 1039 | 998 | 1863 | 25 |
| instalación por defecto (sin `--ignore-scripts=false`) | 1584 | 1059 | 1019 | 1839 | 25 |
| `ui` (Control UI apagado) | 1200 | 837 | 801 | 1474 | 22 |
| `arena2` (`MALLOC_ARENA_MAX=2`) | 1414 | 963 | 924 | 1677 | 25 |
| `semi4` (`NODE_OPTIONS=--max-semi-space-size=4`) | 1313 | 1038 | 993 | 1442 | 25 |
| `ui+arena2` | 1150 | 788 | 751 | 1487 | 22 |
| `ui+semi4` | 1016 | 842 | 801 | 1139 | 22 |
| `ui+arena2+semi4` | 967 | 776 | 732 | 1090 | 22 |

Límites de esta medición (importantes):

- Una sola muestra por variante. Entre ejecuciones del mismo escenario vi diferencias de ~10 a 20 MiB: las diferencias de
  menos de ~30 MiB no se distinguen del ruido.
- El runner tiene 2 núcleos; la Pi 4 tiene 4, y el tamaño de los pools de workers depende de los núcleos
  (`src/infra/worker-pool-sizing.ts`). En la Pi, la base será más alta; los porcentajes pueden no transferirse tal cual.
- Sin tráfico real, sin sesión real de WhatsApp y sin el proceso hijo de Codex (arranca al primer uso).
- En la Pi el proceso medía ~2,0 GB tras días de uso; aquí la base se estabiliza en ~1,0 GB. Esa diferencia no está explicada.
- El arranque de 70 a 80 s que vi en una versión anterior del laboratorio era un fallo de mi script (contaba la instalación
  de npm). El arranque real es de 14 a 18 s en CI.
- `--max-semi-space-size` reduce el pico a costa de más recolecciones de basura; no medí su efecto en CPU bajo carga.
- Un servicio gestionado por `openclaw gateway install` solo conserva flags de heap (`--max-old-space-size` y similares) en
  `NODE_OPTIONS` (`src/daemon/gateway-heap.ts`, `parseHeapControls`); `--max-semi-space-size` se perdería al reinstalar el
  servicio. Un `Environment=` en un drop-in de systemd sí lo mantiene.
- Control UI apagado (`gateway.controlUi.enabled=false`) quita el panel web; el inicio de sesión desde el panel no estaría
  disponible mientras esté apagado. Es un cambio recargable en caliente (`config-reload-plan.ts`), pero no lo he verificado.

## CORRECCIÓN (iteración 5): las cifras de memoria de la iteración 4 estaban mal

La ronda 46258498429 dio ~732 MiB para `ui+arena2+semi4` y ~801 MiB para `ui`. Repetida con diagnóstico (runs 46289775001 y
46291075468; config aplicada verificada con `openclaw config get` y GET / = 404), el resultado estable es otro. Dos réplicas por
variante, que coinciden entre sí (±10 MiB). No sé por qué la ronda anterior dio menos; la retiro.

| Variante | RSS 600 s | Pico | CPU a 600 s |
| --- | --- | --- | --- |
| base | 1015 / 1019 | 1842 / 1804 | 34 / 30 s |
| `semi4` | 1004 / 1010 | 1429 / 1447 | 31 / 32 s |
| `ui` | 992 / 996 | 1785 / 1689 | 26 / 27 s |
| `ui+arena2+semi4` | 910 / 919 | 1349 / 1384 | 30 / 31 s |

- Control UI apagado ahorra ~20 MiB en reposo (no ~200).
- La palanca útil es `--max-semi-space-size=4`: recorta el pico de arranque ~400 MiB sin costo de CPU medible.
- Combinación completa: reposo ~-10 %, pico ~-25 %.

## Iteración 6: unidades transitorias (systemd-test, run 46291443955): 0 fallos

Reproduce la Pi: oficial + plugins externos corriendo como unidad transitoria (`systemd-run`, como `claw on`).
- Sin `--start-cmd`, `install-lite.sh` se niega y no para el gateway.
- Con `--start-cmd`, instala, rearranca y verifica.
- **Un drop-in en `/etc/systemd/system/<unidad>.service.d/` sí aplica a una unidad transitoria**: `MALLOC_ARENA_MAX`,
  `NODE_OPTIONS` y `OPENCLAW_NO_RESPAWN` llegaron al proceso. No hace falta editar `claw` (`patch-claw.sh` queda como alternativa).
- `rollback-lite.sh` restaura el oficial y retira el drop-in.

## Resultado en la Pi real (informado por el usuario, medido por su agente; sin acceso mío a los logs)

| Métrica | Oficial (medido antes) | Lite (informado) |
| --- | --- | --- |
| Hasta "escuchando" | 429 s | 77 s |
| Carga de plugins (`plugins.runtime-post-bind`) | 279 s | 9 s |
| Preparación de módulo whatsapp / bedrock / codex | 185 / 263 / 60 s | < 0,01 s |
| Memoria del gateway | ~2,0 GB | ~1,37 GB |

Confirma la hipótesis: los 4 plugins externos eran el cuello de botella y el lite lo elimina.

Reservas (no resueltas):
- La memoria no es una comparación limpia: ~2,0 GB era un proceso con días de uso real; ~1,37 GB se midió justo tras arrancar.
  Hay que volver a medir tras horas de uso.
- Sin confirmar en este registro: mensaje real de WhatsApp, respuesta de OpenAI/Codex, fallback a Bedrock.
- No sé si la "prueba" fue sobre el servicio real o una instancia aparte.

## Medición posterior en la Pi, con WhatsApp ya vinculado (informada por el usuario)

| Hito | Oficial | Lite |
| --- | --- | --- |
| Carga de plugins | 279 s | 11 s |
| Gateway escuchando | 429 s | 60 s |
| WhatsApp listo | ~518 s | 77 s |

Corrige la tabla anterior: el 77 s de aquel reporte corresponde a "WhatsApp listo", no a "escuchando" (60 s).
Que WhatsApp quede listo con la sesión ya vinculada indica que la sesión se conservó. Sigue sin confirmarse en este registro
un mensaje real entrante y respondido, una respuesta de OpenAI/Codex y el fallback a Bedrock.
