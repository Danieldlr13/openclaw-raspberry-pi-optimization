# Instructions for a coding agent that operates the Pi

Copy the text below to an agent that has shell access to the Raspberry Pi. Replace the `<...>` placeholders.

```
Task: install the "lite" OpenClaw package on this Raspberry Pi and verify that it works.

CONTEXT
- The OpenClaw gateway runs as <DESCRIBE: user unit openclaw-gateway.service | systemd unit NAME | transient unit created by launcher PATH with `systemd-run`>.
- The "lite" package is the SAME OpenClaw release (<VERSION>, built from the official tag) with the whatsapp, amazon-bedrock, codex
  and duckduckgo plugins bundled inside the package. It was tested in CI on aarch64 only with simulated credentials. It has NOT been
  tested with real accounts by this project. The author reports WhatsApp and OpenAI replies working on his own Pi; the Bedrock fallback is unconfirmed. Confirm
  everything on this machine at the end with a real message.
- The package and the scripts come from the user's own build of this project. The user will give you the .tgz, SHA256SUMS and the
  scripts/ folder, or tell you where they are. Do not ask for or store GitHub tokens.

STEPS (decide the details of this machine yourself)
1. Read-only reconnaissance: which user owns the OpenClaw install and the state dir, `openclaw --version` (must equal the package
   version), Node 24.x, free disk (>= 2 GB), how the gateway is started, whether passwordless sudo works for that user.
2. Verify integrity: `sha256sum -c SHA256SUMS`.
3. READ scripts/install.sh and scripts/rollback.sh in full before running them, and summarize for the user what they do.
4. Rehearse (changes nothing): bash scripts/install.sh <package.tgz> --dry-run <unit options>. If it ends with an ERROR, stop and report it.
5. Before the real install, ask the user to confirm the time window: the assistant is offline for the duration (can be a long time).
6. Run the real install (same command without --dry-run). Do not interrupt it. Record the backup directory it prints.
7. Verify and compare with the numbers the user gave you from before:
   - plugin load phase: journalctl -u <unit> | grep "plugins.runtime-post-bind"
   - listening and WhatsApp-ready times: grep -E "http server listening|Listening for WhatsApp" in the same journal
   - per-plugin preparation: grep "plugins.gateway-load.plugin" (modulePreparationMs should be ~0 for the four plugins)
   - memory: ps -eo pid,rss,args --sort=-rss | head -5
   (scripts/measure/startup-report.sh <unit> summarizes all of this)
8. Ask the user to send a real WhatsApp message and a prompt that uses their model provider, and confirm both work.
9. Report: installed version, start and ready times, the numbers above, the backup path, and any warnings. No secrets.

ROLLBACK (if anything fails or the user asks): bash scripts/rollback.sh <backup-dir> [--start-cmd '<command>']

RULES THAT ARE NOT NEGOTIABLE
- Never print or send keys, tokens or the contents of the OpenClaw credentials directory. Mask with XXX.
- Do NOT use `openclaw plugins uninstall`: it deletes channels.<id> from the config.
- Do not delete ~/.openclaw/credentials or ~/.openclaw/npm by hand. Do not run `openclaw update`.
- Do not restart the gateway repeatedly: cold starts are expensive.
- If something does not match what is expected or a command fails, stop and tell the user the exact error. No destructive improvisation.
- If the plugin load phase is still hundreds of seconds after the install, the optimization did not work here: tell the user before continuing.
```
