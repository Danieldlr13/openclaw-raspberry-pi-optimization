# Trust and security

An OpenClaw gateway holds your messaging session (for example WhatsApp) and your model credentials. Whoever supplies the package
you install can read all of it. Treat that as the central fact.

## Why no binaries are published

This project has no ongoing maintenance. A prebuilt package of a security-sensitive assistant, published by someone who will not
rebuild it, goes stale and unpatched while still looking trustworthy. So nothing is published: **you build it yourself**, from the
official OpenClaw release tag, in your own GitHub account, and you can read every step.

## What the build does and does not do

- It checks out `openclaw/openclaw` at the tag you choose and runs OpenClaw's own packaging script with `--bundle-plugin`. **It does not
  modify OpenClaw's source files.** You can confirm that in `.github/workflows/build.yml`.
- The GitHub Actions used by the workflow are pinned to commit SHAs. The pinned versions are old (`v4`); update the pins if you care.
- npm dependencies of the four plugins are resolved from the npm registry when you install on the Pi, as with the official packages.
- On a **public** repository the workflow also creates a build provenance attestation (`actions/attest-build-provenance`) for the
  `.tgz`. That step has not been exercised: it is skipped on private repositories. Verify with `gh attestation verify <file> -R <owner>/<repo>`
  if it ran.
- Always check `SHA256SUMS` against the file you copied to the Pi.

## What the installer does to your machine

Read `scripts/install.sh` before running it. In short: backs up your config, credentials and state; stops the gateway; installs the
package with `npm install -g`; runs `openclaw doctor --fix`; patches `openclaw.json`; writes a systemd drop-in; starts the gateway. It
uses `sudo` only for `systemctl` and the drop-in directory. It never deletes your credentials.

## Updates are on you

The installer sets `update.checkOnStart: false`, because an automatic update would replace the package and undo this. The
consequence is that **you no longer get OpenClaw's security fixes automatically**, and this project will not rebuild for you. To
update OpenClaw:

1. `scripts/rollback.sh <backup-dir>` (back to the official package of the same version),
2. update OpenClaw the normal way,
3. build a new package for the new tag with the `build` workflow and install it again.

If you do not want to keep doing this, do not use this project: the saving is real but small compared with running an unpatched
gateway. The better outcome is for OpenClaw itself to fix the underlying startup cost.

## Reporting

- A vulnerability in **OpenClaw itself**: follow OpenClaw's own `SECURITY.md`.
- A problem in **this repository's scripts or workflow**: open an issue, or use the repository's private vulnerability reporting if
  the maintainer enabled it. There is no support commitment.
