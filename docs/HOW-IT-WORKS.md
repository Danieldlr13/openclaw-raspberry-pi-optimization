# How it works

Everything below was read from OpenClaw **v2026.11.10** (commit `6ea542f`) and checked against measurements. Where something is an
inference and not a verified fact, it says so.

## The problem

1. **Four plugins are not in the main package.** `package.json` `files` excludes `dist/extensions/<id>/**` for `whatsapp`,
   `amazon-bedrock`, `codex` and `duckduckgo`. Three of them also set `openclaw.build.bundledDist: false` in their own
   `package.json`. They are installed as separate npm packages (`@openclaw/whatsapp`, `@openclaw/amazon-bedrock-provider`,
   `@openclaw/codex`, `@openclaw/duckduckgo-plugin`) under `~/.openclaw/npm/projects/`.
2. **External plugins are prepared at every start.** In `src/plugins/loader-module-runtime.ts`, `prepare()` returns almost
   immediately for a plugin whose origin is `bundled` (the `openai` plugin took 0.5 ms). For any other origin it calls
   `preparePluginGenerationArtifact` (`src/plugins/plugin-generation-worker.ts`), which captures the plugin's root together with
   its dependency files into the state directory. Preparation of different plugins runs in parallel, so the start lasts as long
   as the slowest one.
3. **It is slow on a Pi.** On the author's Pi (SD card) the four preparations took 185 s (whatsapp), 263 s (amazon-bedrock),
   60 s (codex) and 57 s (duckduckgo). In a CI test on a GitHub ARM64 runner, whatsapp and codex took about 5 to 6 s and duckduckgo about 30 ms. That gap is larger than a
   CPU difference explains, so **slow SD-card I/O is the suspected cause. It was not proven.** Even a 14-file plugin
   (duckduckgo) took 57 s, so there is also a fixed cost that does not depend on size; its source is unknown.

## The fix

OpenClaw already supports packaging external plugins into the main package:
`scripts/package-openclaw-for-docker.mjs --bundle-plugin <id>` (see OpenClaw's `docs/install/docker.md`, "Source-built images
with selected plugins"). It requires the plugin to be one that the core package excludes, which is exactly these four. The
workflow in this repository runs that script on a clean checkout of an official release tag. It does not patch any OpenClaw
source file.

A bundled plugin has origin `bundled`, so `prepare()` has nothing to capture. In CI the module preparation of all four dropped to
about 0.1 ms; on the author's Pi to under 0.01 s.

## The trap: the old copies win silently

If the four plugins are still *also* installed as external packages (they are on any existing install), the external copy
**wins** over the bundled one without any warning: in `src/plugins/manifest-registry-build.ts` a global plugin with a matching
install record ranks above a bundled plugin with the same id. Installing the new package alone changes nothing (verified in CI:
startup stayed slow and the slow preparation came back).

`openclaw doctor --fix --non-interactive` removes those stale external copies ("Managed npm plugin packages shadow bundled
plugins"). The installer runs it. **Do not use `openclaw plugins uninstall <id>`** for this: it removes `channels.<id>` and
`plugins.entries.<id>` from your config. WhatsApp credentials live in `<state>/credentials/whatsapp/` and do not depend on how the
plugin was installed; in CI a simulated credentials directory was byte-identical before and after install and rollback.

## What the installer changes on your system

| Change | Why | Optional |
| --- | --- | --- |
| Replaces the global `openclaw` package with the bundled-plugins build of the **same version** | the fix | no |
| Runs `openclaw doctor --fix` | removes shadowing external copies | no |
| `update.checkOnStart: false` in `openclaw.json` | otherwise an update could replace the package and undo this | no (see [Trust](TRUST-AND-SECURITY.md)) |
| A systemd drop-in with `OPENCLAW_NO_RESPAWN=1`, `MALLOC_ARENA_MAX=2`, `NODE_OPTIONS=--max-semi-space-size=4`, `NODE_COMPILE_CACHE=/var/tmp/openclaw-compile-cache` | memory (below) | edit `pi-lite.conf` |
| `gateway.controlUi.enabled: false` | saves about 20 MiB | yes: only with `--disable-ui` |

`OPENCLAW_NO_RESPAWN` and `NODE_COMPILE_CACHE` come from OpenClaw's own Raspberry Pi guide. Their effect was **not** measured
separately here.

## Memory

Measured in CI (2 ARM64 cores, no traffic, two replicates per variant that agree within about 10 MiB; see [Results](RESULTS.md)):

- `--max-semi-space-size=4` lowers the **startup peak** by about 400 MiB at no measurable CPU cost, and does not change the idle level.
- `MALLOC_ARENA_MAX=2` lowers idle memory a little.
- Turning the Control UI off saves only about 20 MiB.
- `update.checkOnStart`, `skills.load.watch`, `diagnostics.enabled`, `cron.enabled` and a lower `--max-old-space-size` showed no
  measurable effect (one sample each, within noise).
- Roughly half of the gateway's RSS lives in about 20 worker threads, and OpenClaw has no setting to size those pools.

A service installed with `openclaw gateway install` keeps only heap flags (`--max-old-space-size` and similar) in `NODE_OPTIONS`
(`src/daemon/gateway-heap.ts`), so `--max-semi-space-size` set that way would be dropped on reinstall. A systemd drop-in survives it.
