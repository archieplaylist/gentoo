#!/usr/bin/env bash
# lib/validate.sh - Safe config loader, schema validator, and Gentoo compatibility matrix

if [[ -n "${_GENTOO_VALIDATE_SH:-}" ]]; then
    return 0
fi
readonly _GENTOO_VALIDATE_SH=1

# Allowed configuration keys
readonly -a CONFIG_KEYS=(
    TARGET_DISK
    FILESYSTEM
    ENCRYPT_ROOT
    SWAP_TYPE
    SWAP_SIZE_GIB
    EFI_SIZE_MIB
    INIT_SYSTEM
    LIBC
    STAGE3_VARIANT
    MIRROR_URL
    USE_BINHOST
    MAKEOPTS_JOBS
    CFLAGS_OPT
    ACCEPT_LICENSE
    KERNEL_TYPE
    BOOTLOADER
    HOSTNAME
    TIMEZONE
    LOCALE
    KEYMAP
    USERNAME
    PRIV_ESC
    NETWORK_MANAGER
    ENABLE_SSH
    ENABLE_PRINTING
    ENABLE_GAMING
    ENABLE_DOCKER_ROOTLESS
    ENABLE_FLATPAK
    ENABLE_PKG_TUI
    AUDIO_STACK
    GPU_DRIVER
    DESKTOP_ENV
    DISPLAY_MANAGER
    EXTRA_PACKAGES
)

VALIDATION_ERRORS=()
VALIDATION_WARNINGS=()

# Initialize default config values
init_default_config() {
    : "${TARGET_DISK:=""}"
    : "${FILESYSTEM:="btrfs"}"
    : "${ENCRYPT_ROOT:="no"}"
    : "${SWAP_TYPE:="zram"}"
    : "${SWAP_SIZE_GIB:="8"}"
    : "${EFI_SIZE_MIB:="1024"}"
    : "${INIT_SYSTEM:="systemd"}"
    : "${LIBC:="glibc"}"
    : "${STAGE3_VARIANT:="desktop"}"
    : "${MIRROR_URL:="https://distfiles.gentoo.org"}"
    : "${USE_BINHOST:="yes"}"
    : "${MAKEOPTS_JOBS:="auto"}"
    : "${CFLAGS_OPT:="-march=native -O2 -pipe"}"
    : "${ACCEPT_LICENSE:="@FREE @BINARY-REDISTRIBUTABLE"}"
    : "${KERNEL_TYPE:="gentoo-kernel-bin"}"
    : "${BOOTLOADER:="grub"}"
    : "${HOSTNAME:="gentoo"}"
    : "${TIMEZONE:="UTC"}"
    : "${LOCALE:="en_US.UTF-8"}"
    : "${KEYMAP:="us"}"
    : "${USERNAME:="user"}"
    : "${PRIV_ESC:="sudo"}"
    : "${NETWORK_MANAGER:="networkmanager"}"
    : "${ENABLE_SSH:="no"}"
    : "${ENABLE_PRINTING:="no"}"
    : "${ENABLE_GAMING:="no"}"
    : "${ENABLE_DOCKER_ROOTLESS:="no"}"
    : "${ENABLE_FLATPAK:="no"}"
    : "${ENABLE_PKG_TUI:="yes"}"
    : "${AUDIO_STACK:="pipewire"}"
    : "${GPU_DRIVER:="auto"}"
    : "${DESKTOP_ENV:="none"}"
    : "${DISPLAY_MANAGER:="auto"}"
    : "${EXTRA_PACKAGES:=""}"
}

_is_allowed_key() {
    local candidate="$1"
    local k
    for k in "${CONFIG_KEYS[@]}"; do
        [[ "${k}" == "${candidate}" ]] && return 0
    done
    return 1
}

# Safely parse a KEY="VALUE" config file without executing arbitrary shell code
load_config_file() {
    local file="$1"
    if [[ ! -f "${file}" ]]; then
        log_error "Config file not found: ${file}"
        return 1
    fi

    init_default_config

    local line_no=0
    local line key val
    while IFS= read -r line || [[ -n "${line}" ]]; do
        line_no=$(( line_no + 1 ))
        # Strip trailing CR if present
        line="${line%$'\r'}"
        # Skip blank lines and comments
        [[ "${line}" =~ ^[[:space:]]*$ ]] && continue
        [[ "${line}" =~ ^[[:space:]]*# ]] && continue

        if [[ "${line}" =~ ^[[:space:]]*([A-Z0-9_]+)=(.*)$ ]]; then
            key="${BASH_REMATCH[1]}"
            val="${BASH_REMATCH[2]}"
            if ! _is_allowed_key "${key}"; then
                log_error "Unknown config key '${key}' at ${file}:${line_no}"
                return 1
            fi
            # Strip inline comments when unquoted, or strip matching surrounding quotes
            if [[ "${val}" =~ ^\"(.*)\"[[:space:]]*(#.*)?$ ]]; then
                val="${BASH_REMATCH[1]}"
            elif [[ "${val}" =~ ^\'(.*)\'[[:space:]]*(#.*)?$ ]]; then
                val="${BASH_REMATCH[1]}"
            else
                # Trim inline comment and surrounding whitespace
                val="${val%%#*}"
                val="${val#"${val%%[![:space:]]*}"}"
                val="${val%"${val##*[![:space:]]}"}"
            fi
            printf -v "${key}" '%s' "${val}"
        else
            log_error "Malformed config line at ${file}:${line_no}: ${line}"
            return 1
        fi
    done < "${file}"

    return 0
}

# Export current configuration to a reusable file
save_config_file() {
    local out_file="$1"
    local content
    content="$(cat <<EOF
# Gentoo Installer Configuration
# Generated on $(date -u '+%Y-%m-%d %H:%M:%S UTC')
# Passwords are intentionally excluded; they are prompted at runtime
# or provided via GENTOO_ROOT_PASS / GENTOO_USER_PASS / GENTOO_LUKS_PASS.

# Disk & Filesystem
TARGET_DISK="${TARGET_DISK}"
FILESYSTEM="${FILESYSTEM}"
ENCRYPT_ROOT="${ENCRYPT_ROOT}"
SWAP_TYPE="${SWAP_TYPE}"
SWAP_SIZE_GIB="${SWAP_SIZE_GIB}"
EFI_SIZE_MIB="${EFI_SIZE_MIB}"

# Gentoo Stage3 & Portage
INIT_SYSTEM="${INIT_SYSTEM}"
LIBC="${LIBC}"
STAGE3_VARIANT="${STAGE3_VARIANT}"
MIRROR_URL="${MIRROR_URL}"
USE_BINHOST="${USE_BINHOST}"
MAKEOPTS_JOBS="${MAKEOPTS_JOBS}"
CFLAGS_OPT="${CFLAGS_OPT}"
ACCEPT_LICENSE="${ACCEPT_LICENSE}"

# Kernel & Bootloader
KERNEL_TYPE="${KERNEL_TYPE}"
BOOTLOADER="${BOOTLOADER}"

# System & Identity
HOSTNAME="${HOSTNAME}"
TIMEZONE="${TIMEZONE}"
LOCALE="${LOCALE}"
KEYMAP="${KEYMAP}"
USERNAME="${USERNAME}"
PRIV_ESC="${PRIV_ESC}"

# Networking, Audio & Desktop
NETWORK_MANAGER="${NETWORK_MANAGER}"
ENABLE_SSH="${ENABLE_SSH}"
ENABLE_PRINTING="${ENABLE_PRINTING}"
ENABLE_GAMING="${ENABLE_GAMING}"
ENABLE_DOCKER_ROOTLESS="${ENABLE_DOCKER_ROOTLESS}"
ENABLE_FLATPAK="${ENABLE_FLATPAK}"
ENABLE_PKG_TUI="${ENABLE_PKG_TUI}"
AUDIO_STACK="${AUDIO_STACK}"
GPU_DRIVER="${GPU_DRIVER}"
DESKTOP_ENV="${DESKTOP_ENV}"
DISPLAY_MANAGER="${DISPLAY_MANAGER}"
EXTRA_PACKAGES="${EXTRA_PACKAGES}"
EOF
)"
    mkdir -p "$(dirname "${out_file}")"
    printf '%s\n' "${content}" > "${out_file}"
    chmod 0644 "${out_file}"
}

_add_err() {
    VALIDATION_ERRORS+=("$1")
}

_add_warn() {
    VALIDATION_WARNINGS+=("$1")
}

# Resolve official Gentoo amd64 Stage3 autobuild slug
# Returns: openrc | systemd | desktop-openrc | desktop-systemd |
#          hardened-openrc | hardened-nomultilib-openrc | musl | musl-hardened
resolve_stage3_slug() {
    local init="$1"
    local libc="$2"
    local variant="$3"

    if [[ "${libc}" == "musl" ]]; then
        case "${variant}" in
            hardened|hardened-nomultilib) printf 'musl-hardened' ;;
            *)                            printf 'musl' ;;
        esac
        return 0
    fi

    # glibc
    case "${variant}" in
        minimal)
            printf '%s' "${init}"
            ;;
        desktop)
            printf 'desktop-%s' "${init}"
            ;;
        hardened)
            if [[ "${init}" == "systemd" ]]; then
                printf 'hardened-openrc'
            else
                printf 'hardened-openrc'
            fi
            ;;
        hardened-nomultilib)
            printf 'hardened-nomultilib-openrc'
            ;;
        *)
            printf '%s' "${init}"
            ;;
    esac
}

# Resolve effective display manager when DISPLAY_MANAGER=auto
resolve_display_manager() {
    local de="$1"
    local dm="$2"
    if [[ "${dm}" != "auto" ]]; then
        printf '%s' "${dm}"
        return 0
    fi
    case "${de}" in
        none)   printf 'none' ;;
        plasma) printf 'sddm' ;;
        gnome)  printf 'gdm' ;;
        xfce)   printf 'lightdm' ;;
        *)      printf 'none' ;;
    esac
}

# Check whether an official Gentoo binary host is available for the selected profile
binhost_is_supported() {
    local libc="$1"
    local variant="$2"
    [[ "${libc}" == "glibc" ]] && [[ "${variant}" == "minimal" || "${variant}" == "desktop" ]]
}

# Validate all fields and cross-field Gentoo compatibility rules
validate_config() {
    VALIDATION_ERRORS=()
    VALIDATION_WARNINGS=()

    # Basic required fields & enum validation
    if [[ -z "${TARGET_DISK:-}" ]]; then
        _add_err "TARGET_DISK must not be empty (e.g., /dev/nvme0n1 or /dev/sda)."
    elif [[ ! "${TARGET_DISK}" =~ ^/dev/ ]]; then
        _add_err "TARGET_DISK must be a /dev/... block device path (got: ${TARGET_DISK})."
    fi

    case "${FILESYSTEM:-}" in
        ext4|btrfs|xfs) ;;
        *) _add_err "Invalid FILESYSTEM '${FILESYSTEM:-}'. Expected: ext4 | btrfs | xfs." ;;
    esac

    case "${ENCRYPT_ROOT:-}" in
        yes|no) ;;
        *) _add_err "Invalid ENCRYPT_ROOT '${ENCRYPT_ROOT:-}'. Expected: yes | no." ;;
    esac

    case "${SWAP_TYPE:-}" in
        zram|partition|none) ;;
        *) _add_err "Invalid SWAP_TYPE '${SWAP_TYPE:-}'. Expected: zram | partition | none." ;;
    esac

    if [[ "${SWAP_TYPE:-}" == "partition" ]] && [[ ! "${SWAP_SIZE_GIB:-}" =~ ^[1-9][0-9]*$ ]]; then
        _add_err "SWAP_SIZE_GIB must be a positive integer when SWAP_TYPE=partition (got: ${SWAP_SIZE_GIB:-})."
    fi

    if [[ ! "${EFI_SIZE_MIB:-}" =~ ^[1-9][0-9]*$ ]] || (( EFI_SIZE_MIB < 256 )); then
        _add_err "EFI_SIZE_MIB must be an integer >= 256 (got: ${EFI_SIZE_MIB:-})."
    fi

    case "${INIT_SYSTEM:-}" in
        openrc|systemd) ;;
        *) _add_err "Invalid INIT_SYSTEM '${INIT_SYSTEM:-}'. Expected: openrc | systemd." ;;
    esac

    case "${LIBC:-}" in
        glibc|musl) ;;
        *) _add_err "Invalid LIBC '${LIBC:-}'. Expected: glibc | musl." ;;
    esac

    case "${STAGE3_VARIANT:-}" in
        minimal|desktop|hardened|hardened-nomultilib) ;;
        *) _add_err "Invalid STAGE3_VARIANT '${STAGE3_VARIANT:-}'. Expected: minimal | desktop | hardened | hardened-nomultilib." ;;
    esac

    if [[ ! "${MIRROR_URL:-}" =~ ^https?:// ]]; then
        _add_err "MIRROR_URL must start with http:// or https:// (got: ${MIRROR_URL:-})."
    fi

    case "${USE_BINHOST:-}" in
        yes|no) ;;
        *) _add_err "Invalid USE_BINHOST '${USE_BINHOST:-}'. Expected: yes | no." ;;
    esac

    if [[ "${MAKEOPTS_JOBS:-}" != "auto" ]] && [[ ! "${MAKEOPTS_JOBS:-}" =~ ^[1-9][0-9]*$ ]]; then
        _add_err "MAKEOPTS_JOBS must be 'auto' or a positive integer (got: ${MAKEOPTS_JOBS:-})."
    fi

    case "${KERNEL_TYPE:-}" in
        gentoo-kernel-bin|gentoo-kernel) ;;
        *) _add_err "Invalid KERNEL_TYPE '${KERNEL_TYPE:-}'. Expected: gentoo-kernel-bin | gentoo-kernel." ;;
    esac

    case "${BOOTLOADER:-}" in
        grub|systemd-boot) ;;
        *) _add_err "Invalid BOOTLOADER '${BOOTLOADER:-}'. Expected: grub | systemd-boot." ;;
    esac

    if [[ ! "${HOSTNAME:-}" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]]; then
        _add_err "Invalid HOSTNAME '${HOSTNAME:-}'. Use letters, digits, and hyphens."
    fi

    if [[ -z "${TIMEZONE:-}" ]]; then
        _add_err "TIMEZONE must not be empty (e.g., UTC or America/New_York)."
    fi

    if [[ ! "${USERNAME:-}" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || [[ "${USERNAME}" == "root" ]]; then
        _add_err "Invalid USERNAME '${USERNAME:-}'. Must be a lowercase Linux username (not root)."
    fi

    case "${PRIV_ESC:-}" in
        sudo|doas) ;;
        *) _add_err "Invalid PRIV_ESC '${PRIV_ESC:-}'. Expected: sudo | doas." ;;
    esac

    case "${NETWORK_MANAGER:-}" in
        networkmanager|dhcpcd|iwd) ;;
        *) _add_err "Invalid NETWORK_MANAGER '${NETWORK_MANAGER:-}'. Expected: networkmanager | dhcpcd | iwd." ;;
    esac

    case "${ENABLE_SSH:-}" in
        yes|no) ;;
        *) _add_err "Invalid ENABLE_SSH '${ENABLE_SSH:-}'. Expected: yes | no." ;;
    esac

    case "${ENABLE_PRINTING:-}" in
        yes|no) ;;
        *) _add_err "Invalid ENABLE_PRINTING '${ENABLE_PRINTING:-}'. Expected: yes | no." ;;
    esac

    case "${ENABLE_GAMING:-}" in
        yes|no) ;;
        *) _add_err "Invalid ENABLE_GAMING '${ENABLE_GAMING:-}'. Expected: yes | no." ;;
    esac

    case "${ENABLE_DOCKER_ROOTLESS:-}" in
        yes|no) ;;
        *) _add_err "Invalid ENABLE_DOCKER_ROOTLESS '${ENABLE_DOCKER_ROOTLESS:-}'. Expected: yes | no." ;;
    esac

    case "${ENABLE_FLATPAK:-}" in
        yes|no) ;;
        *) _add_err "Invalid ENABLE_FLATPAK '${ENABLE_FLATPAK:-}'. Expected: yes | no." ;;
    esac

    case "${ENABLE_PKG_TUI:-}" in
        yes|no) ;;
        *) _add_err "Invalid ENABLE_PKG_TUI '${ENABLE_PKG_TUI:-}'. Expected: yes | no." ;;
    esac

    case "${AUDIO_STACK:-}" in
        pipewire|none) ;;
        *) _add_err "Invalid AUDIO_STACK '${AUDIO_STACK:-}'. Expected: pipewire | none." ;;
    esac

    case "${GPU_DRIVER:-}" in
        auto|amdgpu|intel|nvidia|nouveau|virtio|vmware|none) ;;
        *) _add_err "Invalid GPU_DRIVER '${GPU_DRIVER:-}'." ;;
    esac

    case "${DESKTOP_ENV:-}" in
        none|plasma|gnome|xfce) ;;
        *) _add_err "Invalid DESKTOP_ENV '${DESKTOP_ENV:-}'. Expected: none | plasma | gnome | xfce." ;;
    esac

    case "${DISPLAY_MANAGER:-}" in
        auto|sddm|gdm|lightdm|none) ;;
        *) _add_err "Invalid DISPLAY_MANAGER '${DISPLAY_MANAGER:-}'. Expected: auto | sddm | gdm | lightdm | none." ;;
    esac

    # --- Gentoo Compatibility Matrix Guardrails ---

    # 1. musl + systemd is unsupported upstream
    if [[ "${LIBC}" == "musl" ]] && [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        _add_err "Incompatible combination: LIBC=musl requires INIT_SYSTEM=openrc (Gentoo musl profiles do not support systemd)."
    fi

    # 2. hardened Stage3 tarballs on Gentoo amd64 are OpenRC
    if [[ "${STAGE3_VARIANT}" == "hardened" || "${STAGE3_VARIANT}" == "hardened-nomultilib" ]] && [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        _add_err "Incompatible combination: STAGE3_VARIANT=${STAGE3_VARIANT} only ships OpenRC Stage3 tarballs upstream. Use INIT_SYSTEM=openrc or STAGE3_VARIANT=minimal/desktop."
    fi

    # 3. GNOME requires systemd on Gentoo
    if [[ "${DESKTOP_ENV}" == "gnome" ]] && [[ "${INIT_SYSTEM}" != "systemd" ]]; then
        _add_err "Incompatible combination: DESKTOP_ENV=gnome requires INIT_SYSTEM=systemd on Gentoo."
    fi

    # 4. systemd-boot requires systemd init
    if [[ "${BOOTLOADER}" == "systemd-boot" ]] && [[ "${INIT_SYSTEM}" != "systemd" ]]; then
        _add_err "Incompatible combination: BOOTLOADER=systemd-boot requires INIT_SYSTEM=systemd. Use BOOTLOADER=grub with OpenRC."
    fi

    # 5. Proprietary NVIDIA driver requires glibc
    local effective_gpu="${GPU_DRIVER}"
    if [[ "${effective_gpu}" == "auto" ]]; then
        effective_gpu="$(detect_gpu_driver)"
    fi
    if [[ "${effective_gpu}" == "nvidia" ]] && [[ "${LIBC}" == "musl" ]]; then
        _add_err "Incompatible combination: GPU_DRIVER=nvidia (proprietary) is not supported on LIBC=musl. Use nouveau or switch to glibc."
    fi

    # 6. Native gaming (Steam + 32-bit multilib) requires glibc multilib
    if [[ "${ENABLE_GAMING}" == "yes" ]] && [[ "${LIBC}" == "musl" || "${STAGE3_VARIANT}" == "hardened-nomultilib" ]]; then
        _add_err "Incompatible combination: ENABLE_GAMING=yes requires glibc with 32-bit multilib (unsupported on LIBC=${LIBC} / STAGE3_VARIANT=${STAGE3_VARIANT})."
    fi

    # --- Warnings & Auto-Adjustments ---

    # Binhost availability
    if [[ "${USE_BINHOST}" == "yes" ]] && ! binhost_is_supported "${LIBC}" "${STAGE3_VARIANT}"; then
        _add_warn "Official Gentoo binhost is not available for LIBC=${LIBC} / STAGE3_VARIANT=${STAGE3_VARIANT}; USE_BINHOST will be disabled during installation."
    fi

    # gentoo-kernel-bin on musl or hardened
    if [[ "${KERNEL_TYPE}" == "gentoo-kernel-bin" ]] && [[ "${LIBC}" == "musl" || "${STAGE3_VARIANT}" == hardened* ]]; then
        _add_warn "KERNEL_TYPE=gentoo-kernel-bin is prebuilt with standard glibc flags; KERNEL_TYPE=gentoo-kernel (compiled from source) is recommended for ${LIBC}/${STAGE3_VARIANT}."
    fi

    # Desktop + musl caveat
    if [[ "${LIBC}" == "musl" ]] && [[ "${DESKTOP_ENV}" != "none" ]]; then
        _add_warn "Desktop environment (${DESKTOP_ENV}) on musl may require longer compilation times and additional package overrides."
    fi

    (( ${#VALIDATION_ERRORS[@]} == 0 ))
}

print_validation_report() {
    local msg
    for msg in "${VALIDATION_WARNINGS[@]}"; do
        log_warn "${msg}"
    done
    for msg in "${VALIDATION_ERRORS[@]}"; do
        log_error "${msg}"
    done
}
