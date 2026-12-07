# gpkg — Gentoo Package Manager TUI

A modern, mouse-friendly Python 3 + Textual TUI for managing Gentoo Linux (Portage) packages, system updates, USE flags, `~amd64` keywords, overlays, and maintenance tasks.

## Standalone Installation

```bash
sudo ./install.sh
```

This creates an isolated virtualenv in `/opt/gpkg/venv` (never touching Gentoo's system Python), installs `gpkg` + `textual`, creates `/usr/local/bin/gpkg`, and optionally installs `app-portage/eix` for instant package search.

### Options

```bash
./install.sh --no-eix        # Skip emerging app-portage/eix
./install.sh --dry-run       # Preview install steps
sudo ./install.sh --uninstall
```

## Usage

```bash
gpkg          # Launch live Gentoo TUI
gpkg --demo   # Preview UI with simulated Portage data
```
