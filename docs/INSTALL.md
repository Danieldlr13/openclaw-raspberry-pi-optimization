# Install guide

Plan for **a downtime window**: the assistant is offline while the installer stops the gateway, installs the package and starts it
again. The first install on a Pi can take a long while (npm downloads dependencies; the first start also builds a compile cache).

## 0. Before you start

- A working OpenClaw **2026.11.10** (the tested version) on a 64-bit Raspberry Pi OS, with Node 24.x.
- Know how your gateway runs. The installer supports three cases:

| Your gateway runs as | What to pass to `install.sh` |
| --- | --- |
| The standard user unit `openclaw-gateway.service` (`openclaw gateway install`) | nothing; it is auto-detected |
| An ordinary systemd unit (system or user) | `--service NAME` and `--system` or `--user` |
| A **transient** unit created with `systemd-run` by your own launcher script | `--service NAME --system --start-cmd 'YOUR START COMMAND'` ([example](examples/transient-unit.md)) |
| Something else (no systemd) | stop it yourself, use `--no-service`, start it yourself afterwards |

- Run the installer with the **same user that owns the OpenClaw install** (it must be able to write to `$(npm prefix -g)/lib/node_modules`
  and to `~/.openclaw`). If that user needs `sudo` for systemd, passwordless `sudo` must work. The installer checks all this before
  stopping anything.

## 1. Build the package (in your own GitHub account)

1. Fork this repository.
2. *Actions* tab -> **build** -> *Run workflow*. Leave the default tag (`v2026.11.10`) unless you know what you are doing: other
   versions are untested. The workflow lints the scripts, builds the package (about 15 minutes) and runs install/rollback tests
   against real systemd units.
3. When it is green, open the run and download the artifact **openclaw-lite-tgz** (a zip with the `.tgz` and `SHA256SUMS`).
   Downloading artifacts requires being signed in to GitHub.

## 2. Move it to the Pi and verify it

Copy the `.tgz`, `SHA256SUMS` and this repository's `scripts/` folder to the Pi (for example with `scp`), then:

```bash
sha256sum -c SHA256SUMS          # must print OK
```

## 3. Read, then rehearse

Read `scripts/install.sh` (and `scripts/rollback.sh`). Then run the rehearsal; it changes nothing:

```bash
export PATH=/path/to/your/node/bin:$PATH      # so `openclaw`, `node` and `npm` are found
bash scripts/install.sh openclaw-2026.11.10-lite-linux-arm64.tgz --dry-run  [your unit options]
```

It must end with `DRY RUN FINISHED: nothing was changed`. Any `ERROR` means it refused before touching anything; fix the cause it names.

## 4. Install

Run the same command without `--dry-run`. It makes a backup under `~/pi-lite-backups/<timestamp>/` (config, credentials, state), stops the
gateway, installs, runs `doctor --fix`, patches the config, writes the systemd drop-in, starts the gateway and waits for `/startupz`.
**Write down the backup path it prints.**

Options: `--disable-ui` also turns the Control UI off (saves only about 20 MiB and removes the dashboard; off by default).

## 5. Verify

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:18789/startupz     # 200
bash scripts/measure/startup-report.sh <your-unit> [--user]                  # timings, per-plugin load, memory
```

What to look for: `plugins.runtime-post-bind` should be seconds, not hundreds of seconds, and `modulePreparationMs` of the four plugins
close to zero. **If it is still hundreds of seconds, the idea did not work on your system: roll back.** Then send a real WhatsApp message
and an OpenAI/Codex prompt and confirm they work.

## 6. Roll back (if anything is wrong)

```bash
bash scripts/rollback.sh ~/pi-lite-backups/<timestamp> [--service NAME --system|--user] [--start-cmd 'CMD']
```

The unit options are read from the backup, so usually the backup path alone is enough (add `--start-cmd` for a transient unit). Rollback reinstalls
the official package of the same version, restores `openclaw.json` and the credentials, removes the drop-in and reinstalls the four plugins as
external packages. Startup will be slow again.

## Troubleshooting

| Symptom | Cause / fix |
| --- | --- |
| `installed OpenClaw is 'X' but the package is 'Y'` | by design: it only swaps a package for the same version |
| `cannot write to .../lib/node_modules` | run as the user that owns the OpenClaw install |
| `the unit is TRANSIENT ... pass --start-cmd` | see the transient-unit example |
| `the drop-in variables did NOT reach the process` | run `scripts/patch-launcher.sh <your launcher> --dry-run`, review, then apply |
| Startup is still slow after installing | check that `doctor --fix` removed the external copies: `ls ~/.openclaw/npm/projects`; run `startup-report.sh` |
