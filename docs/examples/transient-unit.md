# Example: gateway started by a launcher script with `systemd-run`

Some setups start the gateway with a small script that calls `systemd-run`, which creates a **transient** unit (the file lives in
`/run/systemd/transient/`). A transient unit **disappears when it is stopped**, so `systemctl start <unit>` cannot bring it back; only
your launcher can.

You can recognise it with:

```bash
systemctl cat <unit> | head -1        # first line: "# /run/systemd/transient/<unit>.service"
```

A launcher of that kind looks like this (values are examples):

```bash
sudo systemd-run --quiet --unit=my-gateway --uid=openclaw --gid=openclaw \
  --working-directory=/home/openclaw \
  --setenv=PATH=/home/openclaw/node/bin:/usr/bin \
  /home/openclaw/node/bin/openclaw gateway
```

## Installing with it

Tell the installer how to start the gateway again:

```bash
bash scripts/install.sh <package.tgz> --service my-gateway --system --start-cmd '/usr/local/bin/my-launcher on' --dry-run
```

Without `--start-cmd` the installer **refuses before stopping anything**, because it could not start the gateway again.
`rollback.sh` reads the unit from the backup; pass `--start-cmd` to it as well.

## Do the memory variables reach a transient unit?

In CI they did: a drop-in at `/etc/systemd/system/<unit>.service.d/pi-lite.conf` applied to a unit created with `systemd-run`, and
`MALLOC_ARENA_MAX`, `NODE_OPTIONS` and `OPENCLAW_NO_RESPAWN` appeared in the process environment. The installer re-checks this on your
machine and warns if they did not arrive. In that case, add them to your launcher instead:

```bash
bash scripts/patch-launcher.sh /usr/local/bin/my-launcher --dry-run     # shows the exact lines it would add
bash scripts/patch-launcher.sh /usr/local/bin/my-launcher               # applies, with a timestamped backup
bash scripts/patch-launcher.sh /usr/local/bin/my-launcher --restore /usr/local/bin/my-launcher.bak-pi-lite-<timestamp>
```

It only inserts `--setenv=...` lines after the `systemd-run` line, verifies the result structurally, never modifies existing lines, and
does nothing if the variables are already there.
