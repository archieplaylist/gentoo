# Gentoo Linux Modular Installer (`amd64`, UEFI)

A zero-dependency, modular **Bash** installer for Gentoo Linux that works out of the box on the Gentoo Minimal Installation CD (as well as LiveGUI, SystemRescue, and Arch live ISOs).

## Features

- **Hybrid Workflow (`archinstall`-style)**:
  - Interactive TUI wizard (`dialog` / `whiptail` with automatic pure-Bash ANSI fallback) that exports a reusable `gentoo-install.conf`.
  - Unattended / repeatable installs via `--config <file>`.
- **Disk, Filesystems & Encryption**:
  - Whole-disk UEFI GPT auto-partitioning (`EFI` + optional swap/zram + root).
  - `ext4`, `XFS`, or `Btrfs` (standard subvolumes `@`, `@home`, `@var_log`, `@var_cache`, `@snapshots` with `zstd` compression).
  - Optional **LUKS2** full-disk encryption (`argon2id`).
- **Full Gentoo Stage3 Matrix**:
  - `OpenRC` or `systemd`
  - `glibc` or `musl`
  - `minimal`, `desktop`, `hardened`, and `hardened-nomultilib` Stage3 variants
  - Automatic Stage3 discovery + SHA256/GPG verification
  - Optional official Gentoo binary host (`getbinpkg`) on compatible glibc profiles
  - Built-in compatibility validator preventing invalid combinations (e.g., `musl + systemd`, `gnome + openrc`, `nvidia + musl`)
- **Kernel & Bootloader**:
  - `gentoo-kernel-bin` or `gentoo-kernel` (compiled from source) with `sys-kernel/installkernel` + `dracut` initramfs.
  - Selectable **GRUB2** or **systemd-boot**.
- **Desktop & Post-Base Stack**:
  - Selectable DE/WM: `KDE Plasma`, `GNOME`, `Hyprland`, `Sway`, `Xfce`, or `none` (minimal TTY).
  - Automatic or custom Display Manager (`SDDM`, `GDM`, `greetd + tuigreet`, `LightDM`, `none`).
  - Auto-detected or manual `VIDEO_CARDS` (`amdgpu`, `intel`, `nvidia`, `nouveau`, `virtio`, `vmware`), PipeWire audio, NetworkManager/dhcpcd/iwd, microcode, and `sudo`/`doas`.
  - Optional printing stack (`CUPS`, `Avahi`, `cups-browsed`, `Gutenprint`, `HPLIP`) and native multilib gaming stack (`steam-overlay`, `Steam`, 32-bit `Vulkan`/`Mesa`/`NVIDIA`, `GameMode`, `MangoHud`).
  - Optional **`gpkg` Package Manager TUI** (Python 3 + Textual in isolated `/opt/gpkg/venv` + `app-portage/eix`) for searching, installing, updating `@world`, managing USE flags, `~amd64` keywords, overlays, and Gentoo news.
- **Safety & Resumability**:
  - `--dry-run` simulation mode (no disk or mount modifications).
  - Step-based checkpointing and `--resume`.
  - Timestamped logging with automatic password redaction.

## Quickstart (on Gentoo Live ISO)

```bash
# 1. Interactive wizard (exports ./gentoo-install.conf and runs)
./gentoo-install.sh

# 2. Generate a config file without installing
./gentoo-install.sh --wizard-only my-host.conf

# 3. Simulate an installation (safe dry-run)
./gentoo-install.sh --config config/example.conf --dry-run

# 4. Run from a saved config file
./gentoo-install.sh --config my-host.conf

# 5. Resume after a transient network/emerge interruption
./gentoo-install.sh --config my-host.conf --resume
```

### Unattended Password Injection

Passwords are never stored in `gentoo-install.conf`. For automated/VM installs, supply them via environment variables:

```bash
GENTOO_ROOT_PASS="secret" GENTOO_USER_PASS="secret" GENTOO_LUKS_PASS="secret" \
    ./gentoo-install.sh --config my-host.conf --yes
```

## Testing

### Automated Unit & Dry-Run Tests

```bash
bash tests/run_tests.sh
```

### Static Analysis (ShellCheck)

```bash
shellcheck -x gentoo-install.sh lib/*.sh steps/*.sh tests/*.sh scripts/*.sh
```

### Manual QEMU/KVM UEFI VM Test

```bash
./scripts/test-vm.sh /path/to/install-amd64-minimal-*.iso
```

## Package Manager TUI (`gpkg`)

`gpkg` is installed automatically when `ENABLE_PKG_TUI="yes"` (the default), or can be installed **standalone** on any existing Gentoo Linux system without running the OS installer:

```bash
# Standalone install into isolated /opt/gpkg/venv + /usr/local/bin/gpkg
sudo ./gpkg/install.sh

# Launch live TUI (uses sudo/doas automatically for mutating operations)
gpkg

# Preview the TUI safely on any machine (simulated Portage backend)
gpkg --demo

# Uninstall standalone installation
sudo ./gpkg/install.sh --uninstall
```
