#!/bin/bash
# Uruchom jako root w tym katalogu: bash install.sh
set -euo pipefail

apt-get install -y handbrake-cli eject curl

[ -f /etc/dvd-rip.conf ] || install -m 0600 dvd-rip.conf.example /etc/dvd-rip.conf
install -m 0755 dvd-rip.sh /usr/local/sbin/dvd-rip
cp dvd-rip@.service /etc/systemd/system/
cp 99-dvd-rip.rules /etc/udev/rules.d/
systemctl daemon-reload
udevadm control --reload

echo "Gotowe. Ustaw katalogi w /etc/dvd-rip.conf i wloz plyte (log: journalctl -u 'dvd-rip@*' -f)."
