# Estado

Meta: paquete lite de OpenClaw v2026.11.10 con whatsapp, amazon-bedrock, codex y duckduckgo incluidos, validado en CI
(ARM64) antes de tocar la Pi. Cada iteración se registra abajo.

## Iteraciones

| # | Qué se probó | Resultado |
| --- | --- | --- |
| 1 | Primera construcción con `--bundle-plugin` x4 | **Compila y empaqueta** en ~13 min (run 46252724998), 113 MiB. Aún sin probar que funcione. El sandbox no puede descargar artefactos: toda prueba va en CI |
| 2 | Prueba A/B en CI (run 46254068620): A = lite solo, B = lite + los 4 plugins instalados como externos desde npm (reproduce la Pi) | **Hipótesis confirmada en CI.** A: `modulePreparationMs` de whatsapp/codex/duckduckgo = 0,1 ms (en la Pi: 185 s / 60 s / 57 s). B: la copia externa gana a la incluida y reaparece la captura lenta (codex 6,4 s, whatsapp 5,4 s; arranque 31 s frente a 16 s en A). El runner es más rápido que la Pi y no tiene SD: los tiempos absolutos no se extrapolan; la diferencia estructural sí |

| 3 | Escenario C (run 46255640735): lite + 4 externos + `openclaw doctor --fix --non-interactive`, con credenciales de WhatsApp **simuladas** y config con `channels.whatsapp` | **Funciona.** doctor detecta "Managed npm plugin packages shadow bundled plugins" y los quita ("Removed stale managed install record..."). Credenciales: huella idéntica antes/después. Config `channels.whatsapp` y `plugins.entries.whatsapp.enabled`: sin cambios. Arranque 17 s, `modulePreparationMs` 0,1 ms (como el escenario A). Las carpetas de `npm/projects` quedan en disco pero no se cargan |

## Hallazgos que fijan el procedimiento de instalación en la Pi

1. Instalar solo el paquete lite **no basta**: las copias externas registradas siguen ganando (verificado en B).
2. No usar `openclaw plugins uninstall whatsapp`: según el código borra `channels.whatsapp` y `plugins.entries.whatsapp` de la config.
   Las credenciales de WhatsApp viven en `<stateDir>/credentials/whatsapp/<cuenta>` y no dependen del origen del plugin.
3. Hay que probar en CI si `openclaw doctor --fix` limpia las copias externas sin perder config ni credenciales.
