# openclaw-lite

Ajustes y herramientas para ejecutar el gateway de [OpenClaw](https://github.com/openclaw/openclaw) en una
Raspberry Pi 4 de 4 GB (WhatsApp + OpenAI/Codex + fallback a Bedrock).

Este repo **no contiene el código de OpenClaw**. Guarda solo nuestros cambios; el código original se descarga de
`openclaw/openclaw` en la versión indicada en [`UPSTREAM.md`](UPSTREAM.md).

- `deploy/pi-lite/`: README con los datos medidos y el plan, parches de configuración y drop-in de systemd.
- `scripts/pi-lite/`: medición de arranque y memoria (`bench.sh`, `analyze-trace.mjs`, `startup-report.sh`)
  y aplicación de parches con copia de seguridad (`apply-iteration.sh`).

Empieza por [`deploy/pi-lite/README.md`](deploy/pi-lite/README.md).
