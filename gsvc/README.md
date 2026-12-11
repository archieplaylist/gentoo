# `gsvc` — OpenRC & systemd Service Manager TUI

A modern Python 3 + Textual TUI for managing **OpenRC** and **systemd** services on Gentoo Linux (and any Linux distribution), built as a sister app to `gpkg`.

## Features

- **Auto-detects OpenRC or systemd** (or override via `--backend openrc|systemd`).
- **Full OpenRC support**: `rc-status -a` & `/etc/init.d/*` discovery, Start/Stop/Restart/Reload/**Zap** (crashed services), interactive **Runlevel Picker** (`default`, `boot`, `sysinit`, `shutdown`, `nonetwork`), `/var/log/` log viewer, `/etc/init.d` + `/etc/conf.d` inspector, and built-in `/etc/conf.d/<svc>` editor modal.
- **Full systemd support**: **System & User (`--user`)** scope toggle, unit type filters (`service`, `timer`, `socket`, `all`), Start/Stop/Restart/Reload/Enable/Disable/**Mask**/**Unmask**, `daemon-reload`, `journalctl` log viewer, `systemctl cat` inspector, and drop-in `override.conf` editor modal (with automatic `daemon-reload`).
- **Safe privilege escalation**: Auto-detects `sudo` / `doas`, suspends the TUI cleanly for TTY auth when needed, and writes config files atomically.
- **Interactive Demo Mode**: Preview either init system safely on any machine (`gsvc --demo-openrc` or `gsvc --demo-systemd`).

## Installation

```bash
# Install into isolated /opt/gsvc/venv + /usr/local/bin/gsvc
sudo ./gsvc/install.sh

# Launch live (auto-detects OpenRC or systemd)
gsvc

# Preview safely in demo mode
gsvc --demo-openrc
gsvc --demo-systemd

# Uninstall
sudo ./gsvc/install.sh --uninstall
```

## Keybindings

| Key | Action |
|---|---|
| `/` | Focus search filter |
| `r` | Refresh service list |
| `s` / `x` / `R` | Start / Stop / Restart selected service |
| `l` | View logs |
| `v` | Inspect unit file / init script |
| `e` | Edit config (`/etc/conf.d/<svc>` or systemd `override.conf`) |
| `u` | Open Runlevels picker (OpenRC) or toggle System/User scope (systemd) |
| `q` | Quit |
