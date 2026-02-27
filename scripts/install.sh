#!/usr/bin/env bash

set -euo pipefail

BIN_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/bin/connection-logger.pl"
CFG_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/config/connection-logger.conf.example"
SVC_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/systemd/connection-logger.service"
TIMER_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/systemd/connection-logger.timer"

install -d -m 0755 /usr/local/bin
install -d -m 0755 /etc
install -d -m 0755 /var/log/connection-logger

install -m 0755 "$BIN_SRC" /usr/local/bin/connection-logger.pl

if [[ ! -f /etc/connection-logger.conf ]]; then
  install -m 0644 "$CFG_SRC" /etc/connection-logger.conf
else
  echo "Keeping existing /etc/connection-logger.conf"
fi

install -m 0644 "$SVC_SRC" /etc/systemd/system/connection-logger.service
install -m 0644 "$TIMER_SRC" /etc/systemd/system/connection-logger.timer

systemctl daemon-reload
systemctl enable --now connection-logger.timer
systemctl start connection-logger.service

echo "Installed. Logs: /var/log/connection-logger/status.log and /var/log/connection-logger/daemon.log"
