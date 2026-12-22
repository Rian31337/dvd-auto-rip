# dvd-auto-rip

Insert a DVD and it is ripped to MKV with HandBrake, then ejected. File names follow the Jellyfin layout:

- **movie**: the main title -> `Movie/Movie.mkv`
- **series**: several titles of similar length -> `Series/Season 01/Series - S01E01.mkv`

The mode is detected from title lengths and the disc label. Season and episode numbers also come from the label,
so check the names of the results. Optional notifications go to a Home Assistant webhook.

For Debian/Proxmox. Comments and messages are in Polish.

## Setup

```bash
bash install.sh              # as root
nano /etc/dvd-rip.conf       # output directories, quality, webhook
```

Check what would happen without ripping: `DRY_RUN=1 dvd-rip /dev/sr0`.
Logs: `journalctl -u 'dvd-rip@*' -f`; HandBrake output: `/var/log/dvd-rip-last.log`.

This project does not include or install any copy-protection circumvention, so protected discs may not work.
Only rip discs you are legally allowed to copy.
