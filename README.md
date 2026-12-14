# Gentoo Linux Modular Installer (`amd64`, UEFI)

A zero-dependency, modular **Bash** installer for Gentoo Linux that works out of the box on the Gentoo Minimal Installation CD (as well as LiveGUI, SystemRescue, and Arch live ISOs).

## Features

- **Hybrid Workflow (`archinstall` + NixOS-style per-host profiles)**:
  - Layered per-host configurations: `config/common.conf` (shared OpenRC defaults) + `config/hosts/{desktop,laptop,work,vm}.conf` (host overrides, invoked with `--host <name>`).
  - Live system re-apply (`--host <name> --apply`) to sync optimizations, firewall rules, services, app groups, Flatpaks, and user dotfiles on an already-installed Gentoo machine without touching disks or Stage3.
  - Interactive TUI wizard (`dialog` / `whiptail` with automatic pure-Bash ANSI fallback) that exports a reusable `gentoo-install.conf`, plus standalone `--config <file>` support.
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
- **Kernel, Bootloader, Secure Boot & TPM2**:
  - `gentoo-kernel-bin` or `gentoo-kernel` (compiled from source) with `sys-kernel/installkernel` + `dracut` initramfs.
  - **Unified Kernel Images (UKI)** on unencrypted `/efi` via **systemd-boot** (works on both `systemd` and `OpenRC` via `sys-apps/systemd-utils[boot,ukify]`), with **GRUB2** preserved as a fallback (and for `musl`).
  - **UEFI Secure Boot** via `app-crypt/sbctl` (`ENABLE_SECURE_BOOT="yes"`): auto-generates keys, signs `systemd-boot` + UKIs, installs `/etc/kernel/postinst.d/99-sbctl-sign` for automatic signing on kernel updates, and optionally includes `--microsoft` Option ROM keys.
  - **Native TPM2 LUKS2 Hardware Unlocking** (`ENABLE_TPM2_UNLOCK="yes"`, default PCR `7`, keeping passphrase fallback): uses `systemd-cryptenroll` on `systemd` and `app-crypt/clevis` (GURU) + `tpm2-tools` on `OpenRC`, managed post-boot with `/usr/local/sbin/gentoo-boot-enroll`.
- **Desktop & Post-Base Stack**:
  - Selectable DE: `KDE Plasma` (`plasma`), `GNOME` (`gnome`), `Xfce` (`xfce`), or `none` (minimal TTY), with automatic CJK & emoji fonts (`media-fonts/noto-cjk`, `media-fonts/noto-emoji`) on desktop installs.
  - Automatic or custom Display Manager (`SDDM`, `GDM`, `LightDM`, `none`).
  - Auto-detected or manual `VIDEO_CARDS` (`amdgpu`, `intel`, `nvidia`, `nouveau`, `virtio`, `vmware`), PipeWire audio, NetworkManager/dhcpcd/iwd, microcode, and `sudo`/`doas`.
  - Optional printing stack (`CUPS`, `Avahi`, `cups-browsed`, `Gutenprint`, `HPLIP`), native multilib gaming stack (`steam-overlay`, `Steam`, 32-bit `Vulkan`/`Mesa`/`NVIDIA`, `GameMode`, `MangoHud`), **Rootless Docker** (`docker`, `docker-compose`, `rootlesskit`, `slirp4netns`, `fuse-overlayfs`, `subuid`/`subgid`, OpenRC `supervise-daemon` or systemd user service), and **Flatpak + Flathub** (`ENABLE_FLATPAK`).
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

# 6. Fresh install using a layered per-host profile (desktop | laptop | work | vm)
./gentoo-install.sh --host work --dry-run
./gentoo-install.sh --host work

# 7. Live re-apply on an existing Gentoo system (syncs optimizations, apps, flatpaks & dotfiles)
sudo ./gentoo-install.sh --host work --apply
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
# Standard UEFI VM
./scripts/test-vm.sh /path/to/install-amd64-minimal-*.iso

# UEFI VM with OVMF Secure Boot + virtual TPM2 (swtpm)
./scripts/test-vm.sh --secure-boot --tpm2 /path/to/install-amd64-minimal-*.iso
```

### Post-Boot Secure Boot & TPM2 Enrollment

On systems installed with `ENABLE_SECURE_BOOT="yes"` and/or `ENABLE_TPM2_UNLOCK="yes"`, the installer installs `/usr/local/sbin/gentoo-boot-enroll`:

```bash
# Inspect Secure Boot state, signed UKIs, TPM2 device & LUKS2 slots
sudo gentoo-boot-enroll status

# Enroll Secure Boot keys (when UEFI is in Setup Mode)
sudo gentoo-boot-enroll enroll-keys

# Bind LUKS2 root to TPM2 PCR 7 after rebooting with Secure Boot enabled
sudo gentoo-boot-enroll enroll-tpm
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

## Service Manager TUI (`gsvc`)

`gsvc` is installed automatically when `ENABLE_SVC_TUI="yes"` (the default), or can be installed **standalone** on any OpenRC or systemd Linux system:

```bash
# Standalone install into isolated /opt/gsvc/venv + /usr/local/bin/gsvc
sudo ./gsvc/install.sh

# Launch live TUI (auto-detects OpenRC or systemd)
gsvc

# Preview safely on any machine (simulated OpenRC or systemd)
gsvc --demo-openrc
gsvc --demo-systemd

# Uninstall standalone installation
sudo ./gsvc/install.sh --uninstall
```
