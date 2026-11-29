# Optimización de OpenClaw para Raspberry Pi 4 (4 GB)

> **No oficial.** Sin relación con el proyecto OpenClaw ni con la OpenClaw Foundation. Se ofrece tal cual, sin garantía y
> **sin mantenimiento recurrente**. Lee primero las [limitaciones](docs/LIMITATIONS.md) (en inglés).

[English version](README.md)

En la Raspberry Pi 4 (4 GB, tarjeta SD) del autor, el gateway de [OpenClaw](https://github.com/openclaw/openclaw) tardaba
**unos 8,6 minutos** en tener WhatsApp listo y el proceso usaba unos 2 GB de RAM. Con este proyecto, **la misma versión de
OpenClaw** (`2026.11.10`) tuvo WhatsApp listo en **77 segundos** en la misma Pi. No se modifica el código de OpenClaw: cambia
cómo se empaquetan cuatro plugins.

| Medido en la Pi 4 (4 GB, SD) del autor | Paquete oficial | Con este proyecto |
| --- | --- | --- |
| Carga de plugins al arrancar | 279 s | 11 s |
| Gateway escuchando | 429 s | 60 s |
| WhatsApp listo | ~518 s | 77 s |

La memoria **no** es una comparación limpia y la mejora es modesta: mira los [resultados](docs/RESULTS.md) antes de citar cifras.
Es un usuario con una Pi; tus resultados pueden variar.

**Cómo usarlo:** haz un fork, ejecuta el workflow `build` en la pestaña Actions, descarga el paquete, cópialo a la Pi junto con la
carpeta `scripts/`, lee `scripts/install.sh`, ejecútalo primero con `--dry-run` y después de verdad. Guía completa en
[docs/INSTALL.md](docs/INSTALL.md). **No se publican binarios**: lo construyes tú ([por qué](docs/TRUST-AND-SECURITY.md)).

**Estado de verificación:** la instalación, el arranque y la vuelta atrás están probados automáticamente en ARM64 con credenciales
simuladas. **WhatsApp lo probó el autor en su propia Pi y funciona** (dato reportado por él, no verificado de forma independiente).
**Las respuestas de OpenAI también funcionan** (el autor usa inicio de sesión de ChatGPT/Codex; mismo tipo de dato reportado). El
fallback a Bedrock **no está confirmado**. Comprueba todo con **tus** cuentas enviando un
mensaje real tras instalar. Para volver atrás: `scripts/rollback.sh <carpeta-de-la-copia>`.

Licencia [MIT](LICENSE).
