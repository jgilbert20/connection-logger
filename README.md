# connection-logger

This project provides a small Perl-based reachability logger intended for Debian systems.

## What it does

- Runs once per minute via a `systemd` timer.
- Probes each configured target with either:
  - `icmp` (for local devices such as a cable modem or gateway), or
  - `tcp` (for remote services such as `zoom.us:443` and `meet.google.com:443`).
- Appends one timestamped status line per run to a durable text log.
- Writes a separate event log for internal errors and skipped runs.

## Files

- `bin/connection-logger.pl`: main Perl probe/logger.
- `config/connection-logger.conf.example`: sample configuration.
- `systemd/connection-logger.service`: one-shot systemd unit.
- `systemd/connection-logger.timer`: once-per-minute timer.
- `scripts/install.sh`: root-level installer for Debian systems.

## Log format

Each minute produces one status line in `/var/log/connection-logger/status.log`, for example:

```text
2026-02-27T14:05:00-0500 | cable_modem=UP kind=icmp target=192.168.1.100 latency_ms=0 detail="icmp_reply" | zoom_https=DOWN kind=tcp target=zoom.us:443 latency_ms=n/a detail="Connection_timed_out"
```

Internal operational events go to `/var/log/connection-logger/daemon.log`.

## Install on Debian

Run as root:

```bash
./scripts/install.sh
```

If you need custom targets, edit `/etc/connection-logger.conf` after installation.

## Failure recovery model

- If a single target probe fails, that target is marked `DOWN` and the run continues.
- If DNS fails for a remote TCP target, only that target is marked `DOWN`.
- If the config file is invalid, the run exits non-zero and the reason is written to the event log.
- If a prior minute's run is still active, the next run does not overlap; it logs a skip and exits cleanly.
- Each log write is flushed and `fsync()` is called so results survive abrupt restarts better than buffered writes alone.
