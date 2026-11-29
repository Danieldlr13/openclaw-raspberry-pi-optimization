# OpenClaw optimization for Raspberry Pi 4 (4 GB)

> **Unofficial.** Not affiliated with or endorsed by the OpenClaw project or the OpenClaw Foundation.
> Provided as is, with no warranty and **no ongoing maintenance**. Read [Limitations](docs/LIMITATIONS.md) first.

[Léelo en español](README.es.md)

On the author's Raspberry Pi 4 (4 GB, SD card), the [OpenClaw](https://github.com/openclaw/openclaw) gateway took
**about 8.6 minutes** to have WhatsApp ready, and the process used about 2 GB of RAM. With this project the **same OpenClaw
release** (`2026.11.10`) had WhatsApp ready in **77 seconds** on the same Pi. The code of OpenClaw is not modified; the
change is in how four plugins are packaged.

| Measured on the author's Pi 4 (4 GB, SD) | Official package | With this project |
| --- | --- | --- |
| Plugin loading at startup | 279 s | 11 s |
| Gateway listening | 429 s | 60 s |
| WhatsApp ready | ~518 s | 77 s |
| Module preparation: whatsapp / amazon-bedrock / codex / duckduckgo | 185 / 263 / 60 / 57 s | < 0.01 s |

Memory is **not** a clean comparison and the gain is modest: see [Results](docs/RESULTS.md) before quoting any number.
This is one user on one Pi. Your mileage will vary.

**Verification status**

| What | Status |
| --- | --- |
| Build, install, start and rollback on ARM64 (transient, ordinary and user systemd units), with simulated credentials | automated in CI |
| WhatsApp working after the install | **tested by the author on his own Pi** (self-reported; not independently verified) |
| OpenAI model replies after the install (the author uses a ChatGPT/Codex login) | **tested by the author on his own Pi** (self-reported) |
| The Bedrock fallback after the install | **not confirmed** |

## Why it is slow, in three sentences
OpenClaw ships `whatsapp`, `amazon-bedrock`, `codex` and `duckduckgo` as separate npm packages instead of inside the main
package. At every start the gateway prepares each external plugin by capturing its code and dependencies (thousands of files),
which on a slow SD card took minutes. Packaging those four plugins *inside* the OpenClaw package, using OpenClaw's own
`--bundle-plugin` option, removes that work. Details and code references: [How it works](docs/HOW-IT-WORKS.md).

## What you get
- A GitHub Actions workflow that builds that package from an official OpenClaw release tag and tests it on ARM64.
- `scripts/install.sh`: installs it on your Pi **with a backup first**, and `scripts/rollback.sh` to go back.
- Optional memory settings (`MALLOC_ARENA_MAX=2`, `--max-semi-space-size=4`) that cut the startup memory peak.
- Measurement scripts so you can compare before and after on your own Pi.

**No binaries are published.** You build the package yourself in your own fork. Why: [Trust and security](docs/TRUST-AND-SECURITY.md).

## Quick start
1. **Fork** this repository, open the *Actions* tab, run the **build** workflow (default tag `v2026.11.10`), and download the
   `openclaw-lite-tgz` artifact (it contains the `.tgz` and a `SHA256SUMS` file).
2. Copy both files and this repository's `scripts/` folder to the Pi. Verify: `sha256sum -c SHA256SUMS`.
3. **Read `scripts/install.sh`**, then run it in dry-run mode, which changes nothing:
   `bash scripts/install.sh openclaw-2026.11.10-lite-linux-arm64.tgz --dry-run`
4. Run it for real (the assistant is offline during the install, which can take a while the first time).
5. Send a real WhatsApp message and confirm the assistant answers, and try a prompt that uses your model provider. CI cannot test this
   (it has no real accounts). WhatsApp and OpenAI worked on the author's Pi, but check them with **your** accounts.

Full guide, options and the transient-unit case: [docs/INSTALL.md](docs/INSTALL.md). If you use a coding agent on the Pi, give it
[docs/AGENT-INSTRUCTIONS.md](docs/AGENT-INSTRUCTIONS.md).

## Requirements
64-bit Raspberry Pi OS (aarch64), Node.js 24.x as OpenClaw requires, and a working OpenClaw **2026.11.10** installed. The
installer refuses to run if the installed version differs from the package version: it never upgrades or downgrades.

## License
[MIT](LICENSE). OpenClaw is MIT-licensed by the OpenClaw Foundation; packages built here include its license and notices.
