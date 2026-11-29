# Limitations

Be honest with yourself about these before installing.

## What was tested

| Area | Status |
| --- | --- |
| OpenClaw `v2026.11.10` build on an ARM64 runner | tested, passes |
| Install, start, rollback against a transient systemd unit and an ordinary system unit | tested in CI |
| Standard `systemctl --user` unit | tested in CI **only if the runner has a user session**; otherwise skipped |
| One real Raspberry Pi 4 (4 GB, SD card) | one user's measurements, see [Results](RESULTS.md) |
| WhatsApp working after the install | tested by the author on his own Pi (self-reported; not independently verified) |
| OpenAI model replies after the install (author uses a ChatGPT/Codex login) | tested by the author on his own Pi (self-reported) |
| The Bedrock fallback after the install | **not confirmed** |
| Any other OpenClaw version | **untested**; the installer refuses a different installed version |
| Raspberry Pi 5, 2 GB or 8 GB models, 32-bit OS | untested (OpenClaw needs a 64-bit OS) |
| Other channels (Telegram, Discord...) and other providers | untested; only the four bundled plugins were considered |

## Known gaps

- **No maintenance.** When OpenClaw releases a new version, this project will not follow it. See [Trust and security](TRUST-AND-SECURITY.md).
- **Bundling depends on OpenClaw internals.** `--bundle-plugin` and the plugin loader may change in any release.
- **Worker memory is not addressed.** About half of the gateway's memory is in worker threads whose count OpenClaw does not let you set.
- **The 130-second gap.** Before the fix, about 130 s of the 8.6-minute start fell between two phases whose cause was never identified.
  It disappeared with the fix, so it depended on the external plugins; its exact nature is unknown.
- **The Codex child process** starts on first use and adds memory that idle measurements do not show.
- **Bedrock model discovery** at startup was left as the user configured it; its cost was not measured.
- **Rollback is slow**: it reinstalls the official package and the four external plugins from npm, and the gateway is slow to start again.

## If something goes wrong

Run `scripts/rollback.sh <backup-dir>` with the directory the installer printed. It restores `openclaw.json`, the credentials and the
official package. Add `--restore-state` only if the state itself is damaged (it loses what happened since the backup).
