# dvd-auto-rip

Insert a DVD, get MKV files named for Jellyfin, and the disc is ejected when it is done.

```mermaid
flowchart LR
    A[Insert disc] --> B[Scan titles] --> C{Similar lengths?}
    C -- no --> D[Movie] --> F[Rip with HandBrake]
    C -- yes --> E[Series] --> F
    F --> G[Eject and notify]
```

## Features

- Starts by itself through udev and systemd
- Tells movies from series by title lengths and the disc label
- Reads series name, season and first episode from the label when present
- Keeps all audio tracks (as stereo Opus), subtitles and chapters
- Optional notifications through a Home Assistant webhook, with time left and file size

## Output

```text
/srv/media/movies/My Movie/My Movie.mkv
/srv/media/series/My Series/Season 01/My Series - S01E01.mkv
```

## Requirements

Debian or Proxmox, a DVD drive and root access. `install.sh` installs HandBrake CLI, eject and curl.

## Setup

```bash
git clone https://github.com/Rian31337/dvd-auto-rip.git
cd dvd-auto-rip
bash install.sh              # as root
nano /etc/dvd-rip.conf
```

| Setting | Default | Meaning |
|---|---|---|
| `OUT_MOVIES` | `/srv/media/movies` | where movies go |
| `OUT_SERIES` | `/srv/media/series` | where series go |
| `QUALITY` | `20` | x264 RF, lower is better quality and bigger files |
| `MIN_EP_SEC` | `900` | shortest episode, in seconds |
| `MAX_EP_SEC` | `7200` | longest episode, in seconds |
| `HA_WEBHOOK_URL` | empty | Home Assistant webhook |

## Usage

| Task | Command |
|---|---|
| Rip | insert a disc |
| Only show the detected mode | `DRY_RUN=1 dvd-rip /dev/sr0` |
| Follow progress | `journalctl -u 'dvd-rip@*' -f` |
| HandBrake output | `/var/log/dvd-rip-last.log` |

## Status and limitations

Adapted from a private homelab setup. To make it public, fixed paths were moved to a config file.

**Tested:** shell syntax and ShellCheck only.

**Not tested in this public version:**
- `install.sh`
- ripping a real disc, for both movies and series

**Not done:**
- Copy-protected discs are not supported: the project does not include or install any circumvention tools.
- There is no metadata lookup. Names come from the disc label, so check them; a label without an episode number continues from the last file in the season folder.
- A movie disc with several long extras can be mistaken for a series.
- Only one disc is ripped at a time, even with several drives.
- There are no automated tests or CI in the repo.
- Comments and messages are in Polish only.

Only rip discs you are legally allowed to copy.

## License

No license has been chosen yet, so all rights are reserved for now.
