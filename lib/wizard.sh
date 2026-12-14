#!/usr/bin/env bash
# lib/wizard.sh - Interactive configuration wizard (archinstall-style hybrid workflow)

if [[ -n "${_GENTOO_WIZARD_SH:-}" ]]; then
    return 0
fi
readonly _GENTOO_WIZARD_SH=1

run_wizard() {
    local export_path="${1:-./gentoo-install.conf}"

    init_default_config

    tui_msgbox "Welcome to Gentoo Linux Installer" \
"This wizard will guide you through configuring a Gentoo Linux (amd64 UEFI) installation.

When finished, your choices will be saved to:
  ${export_path}

No disks will be modified until you review the full summary and confirm."

    # 1. Target Disk
    local disk_items=()
    local line d_path d_size d_model
    while IFS='|' read -r d_path d_size d_model; do
        [[ -z "${d_path}" ]] && continue
        disk_items+=("${d_path}" "${d_size} - ${d_model}")
    done < <(list_block_disks)

    if (( ${#disk_items[@]} > 0 )); then
        disk_items+=("manual" "Enter a custom /dev/... path manually")
        TARGET_DISK="$(tui_menu "Target Disk" "Select the disk to WIPE and install Gentoo onto:" "${disk_items[@]}")"
        if [[ "${TARGET_DISK}" == "manual" ]]; then
            TARGET_DISK="$(tui_input "Target Disk" "Enter target block device path (e.g. /dev/nvme0n1):" "/dev/sda")"
        fi
    else
        TARGET_DISK="$(tui_input "Target Disk" "No disks auto-detected. Enter target block device path:" "/dev/sda")"
    fi

    # 2. Filesystem & Encryption
    FILESYSTEM="$(tui_menu "Root Filesystem" "Choose the root filesystem:" \
        "btrfs" "Btrfs with subvolumes (@, @home, @var_log, @var_cache, @snapshots) + zstd" \
        "ext4"  "Classic ext4 filesystem" \
        "xfs"   "High-performance XFS journaling filesystem")"

    if tui_yesno "Disk Encryption (LUKS2)" "Encrypt the root partition with LUKS2 full-disk encryption?" "no"; then
        ENCRYPT_ROOT="yes"
    else
        ENCRYPT_ROOT="no"
    fi

    SWAP_TYPE="$(tui_menu "Swap Configuration" "Choose swap strategy:" \
        "zram"      "Compressed RAM swap via zram (recommended for SSDs)" \
        "partition" "Dedicated swap partition on disk" \
        "none"      "No swap")"

    if [[ "${SWAP_TYPE}" == "partition" ]]; then
        local default_swap
        default_swap="$(detect_ram_gib)"
        (( default_swap > 16 )) && default_swap=16
        SWAP_SIZE_GIB="$(tui_input "Swap Size" "Swap partition size in GiB:" "${default_swap}")"
    fi

    # 3. Libc, Init System & Stage3 Variant (filtered by compatibility)
    LIBC="$(tui_menu "C Library (libc)" "Choose the system C library:" \
        "glibc" "GNU C Library (standard, full binary/desktop/NVIDIA compatibility)" \
        "musl"  "musl libc (lightweight, OpenRC-only, source-compiled)")"

    if [[ "${LIBC}" == "musl" ]]; then
        INIT_SYSTEM="openrc"
        STAGE3_VARIANT="$(tui_menu "Stage3 Variant (musl)" "Choose musl Stage3 flavor:" \
            "minimal"  "Standard musl OpenRC Stage3" \
            "hardened" "Hardened musl OpenRC Stage3")"
    else
        INIT_SYSTEM="$(tui_menu "Init System" "Choose the init system:" \
            "systemd" "systemd (recommended for GNOME, systemd-boot, modern desktop)" \
            "openrc"  "OpenRC (traditional Gentoo init, supports hardened Stage3)")"

        if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
            STAGE3_VARIANT="$(tui_menu "Stage3 Variant (systemd)" "Choose Stage3 flavor:" \
                "desktop" "Desktop systemd Stage3 (pre-configured desktop USE flags)" \
                "minimal" "Minimal systemd Stage3")"
        else
            STAGE3_VARIANT="$(tui_menu "Stage3 Variant (OpenRC)" "Choose Stage3 flavor:" \
                "desktop"             "Desktop OpenRC Stage3" \
                "minimal"             "Minimal OpenRC Stage3" \
                "hardened"            "Hardened OpenRC Stage3" \
                "hardened-nomultilib" "Hardened no-multilib OpenRC Stage3")"
        fi
    fi

    if binhost_is_supported "${LIBC}" "${STAGE3_VARIANT}"; then
        if tui_yesno "Gentoo Binary Host (getbinpkg)" "Enable official Gentoo binary packages (getbinpkg) for much faster installation?" "yes"; then
            USE_BINHOST="yes"
        else
            USE_BINHOST="no"
        fi
    else
        USE_BINHOST="no"
    fi

    MIRROR_URL="$(tui_input "Gentoo Mirror" "Enter Gentoo distfiles/releases mirror URL:" "${MIRROR_URL}")"

    # 4. Kernel & Bootloader
    if [[ "${LIBC}" == "musl" || "${STAGE3_VARIANT}" == hardened* ]]; then
        KERNEL_TYPE="$(tui_menu "Kernel Strategy" "Choose distribution kernel (gentoo-kernel recommended for ${LIBC}/${STAGE3_VARIANT}):" \
            "gentoo-kernel"     "Compile distribution kernel from source with profile toolchain" \
            "gentoo-kernel-bin" "Prebuilt binary distribution kernel (fast, standard glibc build)")"
    else
        KERNEL_TYPE="$(tui_menu "Kernel Strategy" "Choose distribution kernel:" \
            "gentoo-kernel-bin" "Prebuilt binary distribution kernel (fastest, recommended)" \
            "gentoo-kernel"     "Compile distribution kernel from source")"
    fi

    if [[ "${LIBC}" == "glibc" ]]; then
        BOOTLOADER="$(tui_menu "UEFI Bootloader" "Choose UEFI bootloader:" \
            "systemd-boot" "systemd-boot (recommended for UKI + Secure Boot; works on systemd & OpenRC)" \
            "grub"         "GRUB2 (classic fallback; supports Btrfs snapshots, dual-boot)")"
    else
        BOOTLOADER="grub"
    fi

    if [[ "${BOOTLOADER}" == "systemd-boot" ]]; then
        if tui_yesno "Unified Kernel Images (UKI)" "Bundle kernel, initramfs, and cmdline into Unified Kernel Images on /efi?" "yes"; then
            ENABLE_UKI="yes"
        else
            ENABLE_UKI="no"
        fi

        if [[ "${ENABLE_UKI}" == "yes" ]]; then
            if tui_yesno "UEFI Secure Boot (sbctl)" "Sign systemd-boot and UKIs for UEFI Secure Boot via sbctl?" "yes"; then
                ENABLE_SECURE_BOOT="yes"
                if tui_yesno "Microsoft UEFI Keys" "Include Microsoft 3rd-party UEFI keys (--microsoft) for GPU/NVMe/NIC Option ROM compatibility?" "yes"; then
                    SECURE_BOOT_INCLUDE_MS_KEYS="yes"
                else
                    SECURE_BOOT_INCLUDE_MS_KEYS="no"
                fi
            else
                ENABLE_SECURE_BOOT="no"
            fi
        else
            ENABLE_SECURE_BOOT="no"
        fi
    else
        ENABLE_UKI="no"
        ENABLE_SECURE_BOOT="no"
    fi

    if [[ "${ENCRYPT_ROOT}" == "yes" ]]; then
        if tui_yesno "TPM2 Hardware Unlocking" "Prepare native TPM2 auto-unlocking for LUKS2 root (with passphrase fallback)?" "yes"; then
            ENABLE_TPM2_UNLOCK="yes"
            TPM2_PCRS="$(tui_input "TPM2 PCRs" "TPM2 PCR indices to bind (7 = Secure Boot state; 0+7 = firmware + Secure Boot):" "${TPM2_PCRS}")"
        else
            ENABLE_TPM2_UNLOCK="no"
        fi
    else
        ENABLE_TPM2_UNLOCK="no"
    fi

    # 5. System Identity
    HOSTNAME="$(tui_input "Hostname" "Enter system hostname:" "${HOSTNAME}")"
    TIMEZONE="$(tui_input "Timezone" "Enter timezone (e.g., UTC, America/New_York, Asia/Tokyo):" "${TIMEZONE}")"
    LOCALE="$(tui_input "Locale" "Enter primary locale:" "${LOCALE}")"
    KEYMAP="$(tui_input "Console Keymap" "Enter console keymap (e.g., us, uk, de):" "${KEYMAP}")"
    USERNAME="$(tui_input "User Account" "Enter regular username to create:" "${USERNAME}")"
    PRIV_ESC="$(tui_menu "Privilege Escalation" "Choose privilege escalation tool:" \
        "sudo" "app-admin/sudo (standard)" \
        "doas" "app-admin/doas (minimal OpenBSD doas)")"

    # 6. Networking, Audio & Desktop
    NETWORK_MANAGER="$(tui_menu "Networking" "Choose network manager:" \
        "networkmanager" "NetworkManager (recommended for desktops & Wi-Fi)" \
        "dhcpcd"         "dhcpcd (lightweight DHCP client)" \
        "iwd"            "iwd (Intel wireless daemon)")"

    if tui_yesno "OpenSSH Server" "Enable SSH server (sshd) on boot?" "no"; then
        ENABLE_SSH="yes"
    else
        ENABLE_SSH="no"
    fi

    if tui_yesno "Printing Support" "Enable printing support (CUPS, Avahi network discovery, Gutenprint & HPLIP drivers)?" "no"; then
        ENABLE_PRINTING="yes"
    else
        ENABLE_PRINTING="no"
    fi

    if [[ "${LIBC}" == "glibc" ]] && [[ "${STAGE3_VARIANT}" != "hardened-nomultilib" ]]; then
        if tui_yesno "Gaming Support" "Enable native gaming support (Steam via steam-overlay, 32-bit Vulkan/Mesa, GameMode, MangoHud)?" "no"; then
            ENABLE_GAMING="yes"
        else
            ENABLE_GAMING="no"
        fi
    else
        ENABLE_GAMING="no"
    fi

    if tui_yesno "Rootless Docker" "Install & configure Rootless Docker (docker, docker-compose, rootlesskit, slirp4netns, fuse-overlayfs)?" "no"; then
        ENABLE_DOCKER_ROOTLESS="yes"
    else
        ENABLE_DOCKER_ROOTLESS="no"
    fi

    if tui_yesno "Flatpak + Flathub" "Install Flatpak (sys-apps/flatpak) and automatically add the Flathub remote?" "no"; then
        ENABLE_FLATPAK="yes"
    else
        ENABLE_FLATPAK="no"
    fi

    if tui_yesno "Package Manager TUI (gpkg)" "Install gpkg (Gentoo Textual Package Manager TUI + eix) for managing packages, updates, USE flags, and overlays?" "yes"; then
        ENABLE_PKG_TUI="yes"
    else
        ENABLE_PKG_TUI="no"
    fi

    AUDIO_STACK="$(tui_menu "Audio Stack" "Choose audio server:" \
        "pipewire" "PipeWire + WirePlumber (modern audio/video routing)" \
        "none"     "No audio server (headless / server)")"

    local detected_gpu
    detected_gpu="$(detect_gpu_driver)"
    local gpu_items=(
        "auto"    "Auto-detect (currently detected: ${detected_gpu})"
        "amdgpu"  "AMD Radeon (amdgpu + radeonsi)"
        "intel"   "Intel integrated / Arc (intel)"
        "nouveau" "NVIDIA open-source (nouveau)"
        "virtio"  "QEMU/KVM VirtIO GPU (virgl)"
        "vmware"  "VMware / VirtualBox GPU"
        "none"    "No dedicated GPU driver (headless)"
    )
    if [[ "${LIBC}" == "glibc" ]]; then
        gpu_items=("auto" "Auto-detect (currently detected: ${detected_gpu})" "nvidia" "NVIDIA proprietary (x11-drivers/nvidia-drivers)" "${gpu_items[@]:2}")
    fi
    GPU_DRIVER="$(tui_menu "GPU Driver" "Select graphics driver (VIDEO_CARDS):" "${gpu_items[@]}")"

    local de_items=(
        "none"   "Minimal TTY only (no desktop environment)"
        "plasma" "KDE Plasma Desktop (Wayland/X11 + SDDM)"
        "xfce"   "Xfce4 Lightweight Desktop (+ LightDM)"
    )
    if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        de_items=(
            "none"   "Minimal TTY only (no desktop environment)"
            "plasma" "KDE Plasma Desktop (Wayland/X11 + SDDM)"
            "gnome"  "GNOME Desktop (Wayland + GDM)"
            "xfce"   "Xfce4 Lightweight Desktop (+ LightDM)"
        )
    fi
    DESKTOP_ENV="$(tui_menu "Desktop Environment" "Choose desktop environment:" "${de_items[@]}")"

    if [[ "${DESKTOP_ENV}" != "none" ]]; then
        local auto_dm
        auto_dm="$(resolve_display_manager "${DESKTOP_ENV}" "auto")"
        DISPLAY_MANAGER="$(tui_menu "Display Manager" "Choose display manager:" \
            "auto"    "Automatic for ${DESKTOP_ENV} (${auto_dm})" \
            "sddm"    "SDDM (Qt/Wayland/X11)" \
            "gdm"     "GDM (GNOME Display Manager)" \
            "lightdm" "LightDM (lightweight GTK greeter)" \
            "none"    "None (start manually from TTY)")"
    else
        DISPLAY_MANAGER="none"
    fi

    EXTRA_PACKAGES="$(tui_input "Extra Packages" "Optional space-separated extra Gentoo packages (e.g., app-editors/neovim app-misc/tmux):" "")"

    # Save config file
    save_config_file "${export_path}"
    log_ok "Configuration exported to: ${export_path}"
}

# Prompt for required passwords if not supplied via environment variables
prompt_missing_secrets() {
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        : "${GENTOO_ROOT_PASS:=dryrun-root}"
        : "${GENTOO_USER_PASS:=dryrun-user}"
        : "${GENTOO_LUKS_PASS:=dryrun-luks}"
        return 0
    fi

    if [[ -z "${GENTOO_ROOT_PASS:-}" ]]; then
        GENTOO_ROOT_PASS="$(tui_password "Root Password" "Enter root password")"
    fi
    if [[ -z "${GENTOO_USER_PASS:-}" ]]; then
        GENTOO_USER_PASS="$(tui_password "User Password" "Enter password for user '${USERNAME}'")"
    fi
    if [[ "${ENCRYPT_ROOT}" == "yes" ]] && [[ -z "${GENTOO_LUKS_PASS:-}" ]]; then
        GENTOO_LUKS_PASS="$(tui_password "LUKS2 Passphrase" "Enter disk encryption passphrase for ${TARGET_DISK}")"
    fi
    export GENTOO_ROOT_PASS GENTOO_USER_PASS GENTOO_LUKS_PASS
}
