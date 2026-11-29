# Results

Read the limits at the bottom before quoting any number.

## On a real Raspberry Pi 4 (4 GB, SD card, aarch64, Node 24.22.3, OpenClaw 2026.11.10)

One user, one Pi. Numbers were taken from the gateway's own startup log (`startup phase:` lines) by the author's own agent, with
WhatsApp already linked. I did not see those logs myself.

| Milestone | Official package | With this project |
| --- | --- | --- |
| Plugin loading (`plugins.runtime-post-bind`) | 279 s | 11 s |
| Gateway HTTP listening | 429 s | 60 s |
| WhatsApp ready | ~518 s (8.6 min) | 77 s (1.3 min) |
| Module preparation: whatsapp | 185 s | < 0.01 s |
| Module preparation: amazon-bedrock | 263 s | < 0.01 s |
| Module preparation: codex | 60 s | < 0.01 s |
| Module preparation: duckduckgo | 57 s | < 0.01 s |
| Gateway process memory | ~2.0 GB | ~1.37 GB |

**The memory row is not a fair comparison.** The 2.0 GB was a process that had been running for days with real use; the 1.37 GB
was measured shortly after a fresh start. A freshly started gateway always uses less. In CI, the same package went from about
1.8 GB to about 1.0 GB during its first minutes. Re-measure after hours of use before claiming any saving.

After installing, the author tested WhatsApp and OpenAI replies (he uses a ChatGPT/Codex login) on that Pi and reports that both work.
That is self-reported and was not independently verified. Not confirmed: the Bedrock fallback after the install. CI could not test any
of this (no real accounts).

## In CI (GitHub Actions ARM64 runner, 2 cores, Neoverse-N2), idle gateway, no traffic

Two replicates per variant, sampled at 600 s. Replicates agree within about 10 MiB.

| Variant | RSS at 600 s (MiB) | Startup peak (MiB) | CPU at 600 s (s) |
| --- | --- | --- | --- |
| baseline (lite package, no extras) | 1015 / 1019 | 1842 / 1804 | 34 / 30 |
| `--max-semi-space-size=4` | 1004 / 1010 | 1429 / 1447 | 31 / 32 |
| Control UI off | 992 / 996 | 1785 / 1689 | 26 / 27 |
| UI off + `MALLOC_ARENA_MAX=2` + semi-space 4 | 910 / 919 | 1349 / 1384 | 30 / 31 |

Read it as: the useful lever is the startup **peak** (about -25 %); idle memory improves only about 10 %.

Install, systemd and rollback tests (all passing in CI, with simulated credentials):
official package + external plugins -> install -> start -> rollback, against a transient unit (`systemd-run`) and an ordinary
system unit. A standard `systemctl --user` unit is tested too, but is skipped if the runner has no user session; check the
workflow log of your own run to see which it was.

## Errata (kept on purpose)

- An early lab round reported 732 MiB idle for the full combination and a large saving from turning the Control UI off. Repeating
  it with the applied config verified did **not** reproduce it. Those numbers are retracted. The cause of that round's lower
  readings is unknown.
- An early version of the lab script reported startups of 70 to 80 s; that was a bug (it counted the npm install). Real
  startup in CI is 14 to 18 s.

## Limits

- Single Pi, single user, single OpenClaw version.
- CI has 2 cores; a Pi 4 has 4, and OpenClaw sizes its worker pools by core count, so a Pi will use more memory than CI.
- The CI runner is faster than a Pi and has no SD card: absolute CI times do not transfer. The plugin-preparation difference is
  structural and does.
- Idle only. The Codex child process starts on first use and is not included in idle numbers.
- `--max-semi-space-size` trades memory for more frequent garbage collection; its CPU cost under real load was not measured.
