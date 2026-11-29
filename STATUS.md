# Estado

Meta: paquete lite de OpenClaw v2026.11.10 con whatsapp, amazon-bedrock, codex y duckduckgo incluidos, validado en CI
(ARM64) antes de tocar la Pi. Cada iteración se registra abajo.

## Iteraciones

| # | Qué se probó | Resultado |
| --- | --- | --- |
| 1 | Primera construcción con `--bundle-plugin` x4 | **Compila y empaqueta** en ~13 min (run 46252724998), 113 MiB. Aún sin probar que funcione. El sandbox no puede descargar artefactos: toda prueba va en CI |
