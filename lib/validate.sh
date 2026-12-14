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
    ENABLE_UKI
    ENABLE_SECURE_BOOT
    SECURE_BOOT_INCLUDE_MS_KEYS
    ENABLE_TPM2_UNLOCK
    TPM2_PCRS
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
    ENABLE_SVC_TUI
    AUDIO_STACK
    GPU_DRIVER
    DESKTOP_ENV
    DISPLAY_MANAGER
    EXTRA_PACKAGES
    IS_VM
    ENABLE_LAPTOP
    GIT_NAME
    GIT_EMAIL
    SSH_PASSWORD_AUTH
    SSH_AUTHORIZED_KEYS
    ENABLE_OPTIMIZATIONS
    ENABLE_FIREWALL
    FIREWALL_TCP_PORTS
    FIREWALL_UDP_PORTS
    ZRAM_PERCENT
    EXTRA_FSTAB_ENTRIES
    ENABLE_TAILSCALE
    ENABLE_SMARTD
    ENABLE_VIRT_MANAGER
    ENABLE_VIRTUALBOX
    ENABLE_SUNSHINE
    ENABLE_MOONLIGHT
    ENABLE_EASYEFFECTS
    ENABLE_VM_GUEST
    ENABLE_BLUETOOTH
    APP_GROUP_BASE
    APP_GROUP_BROWSERS
    APP_GROUP_MEDIA
    APP_GROUP_OFFICE
    APP_GROUP_COMMS
    APP_GROUP_EDITOR
    APP_GROUP_DEV
    APP_GROUP_GAMING
    APP_GROUP_WORK
    APP_GROUP_AI
    FLATPAK_APPS
    ENABLE_HOME_CONFIGS
    WORK_ALIASES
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
    : "${ENABLE_UKI:="no"}"
    : "${ENABLE_SECURE_BOOT:="no"}"
    : "${SECURE_BOOT_INCLUDE_MS_KEYS:="yes"}"
    : "${ENABLE_TPM2_UNLOCK:="no"}"
    : "${TPM2_PCRS:="7"}"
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
    : "${ENABLE_SVC_TUI:="yes"}"
    : "${AUDIO_STACK:="pipewire"}"
    : "${GPU_DRIVER:="auto"}"
    : "${DESKTOP_ENV:="none"}"
    : "${DISPLAY_MANAGER:="auto"}"
    : "${EXTRA_PACKAGES:=""}"
    : "${IS_VM:="no"}"
    : "${ENABLE_LAPTOP:="no"}"
    : "${GIT_NAME:=""}"
    : "${GIT_EMAIL:=""}"
    : "${SSH_PASSWORD_AUTH:="no"}"
    : "${SSH_AUTHORIZED_KEYS:=""}"
    : "${ENABLE_OPTIMIZATIONS:="yes"}"
    : "${ENABLE_FIREWALL:="no"}"
    : "${FIREWALL_TCP_PORTS:=""}"
    : "${FIREWALL_UDP_PORTS:=""}"
    : "${ZRAM_PERCENT:="auto"}"
    : "${EXTRA_FSTAB_ENTRIES:=""}"
    : "${ENABLE_TAILSCALE:="no"}"
    : "${ENABLE_SMARTD:="no"}"
    : "${ENABLE_VIRT_MANAGER:="no"}"
    : "${ENABLE_VIRTUALBOX:="no"}"
    : "${ENABLE_SUNSHINE:="no"}"
    : "${ENABLE_MOONLIGHT:="no"}"
    : "${ENABLE_EASYEFFECTS:="no"}"
    : "${ENABLE_VM_GUEST:="no"}"
    : "${ENABLE_BLUETOOTH:="no"}"
    : "${APP_GROUP_BASE:="no"}"
    : "${APP_GROUP_BROWSERS:="no"}"
    : "${APP_GROUP_MEDIA:="no"}"
    : "${APP_GROUP_OFFICE:="no"}"
    : "${APP_GROUP_COMMS:="no"}"
    : "${APP_GROUP_EDITOR:="no"}"
    : "${APP_GROUP_DEV:="no"}"
    : "${APP_GROUP_GAMING:="no"}"
    : "${APP_GROUP_WORK:="no"}"
    : "${APP_GROUP_AI:="no"}"
    : "${FLATPAK_APPS:=""}"
    : "${ENABLE_HOME_CONFIGS:="no"}"
    : "${WORK_ALIASES:="no"}"
}

# Reset all config variables so successive loads start cleanly
reset_config_vars() {
    local k
    for k in "${CONFIG_KEYS[@]}"; do
        unset "${k}"
    done
    init_default_config
}

is_gaming_enabled() {
    [[ "${ENABLE_GAMING:-no}" == "yes" || "${APP_GROUP_GAMING:-no}" == "yes" ]]
}

_is_allowed_key() {
    local candidate="$1"
    local k
    for k in "${CONFIG_KEYS[@]}"; do
        [[ "${k}" == "${candidate}" ]] && return 0
    done
    return 1
}

# Safely parse a KEY="VALUE" (or KEY+="VALUE") config file without executing arbitrary shell code
_parse_config_file() {
    local file="$1"
    if [[ ! -f "${file}" ]]; then
        log_error "Config file not found: ${file}"
        return 1
    fi

    local line_no=0
    local line key op val cur
    while IFS= read -r line || [[ -n "${line}" ]]; do
        line_no=$(( line_no + 1 ))
        # Strip trailing CR if present
        line="${line%$'\r'}"
        # Skip blank lines and comments
        [[ "${line}" =~ ^[[:space:]]*$ ]] && continue
        [[ "${line}" =~ ^[[:space:]]*# ]] && continue

        if [[ "${line}" =~ ^[[:space:]]*([A-Z0-9_]+)(\+?=)(.*)$ ]]; then
            key="${BASH_REMATCH[1]}"
            op="${BASH_REMATCH[2]}"
            val="${BASH_REMATCH[3]}"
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
            if [[ "${op}" == "+=" ]]; then
                cur="${!key:-}"
                # Trim leading whitespace on appended fragment and join cleanly
                val="${val#"${val%%[![:space:]]*}"}"
                if [[ -n "${cur}" && -n "${val}" ]]; then
                    printf -v "${key}" '%s %s' "${cur}" "${val}"
                elif [[ -n "${val}" ]]; then
                    printf -v "${key}" '%s' "${val}"
                fi
            else
                printf -v "${key}" '%s' "${val}"
            fi
        else
            log_error "Malformed config line at ${file}:${line_no}: ${line}"
            return 1
        fi
    done < "${file}"

    return 0
}

# Load a standalone configuration file (resets to defaults first)
load_config_file() {
    local file="$1"
    reset_config_vars
    _parse_config_file "${file}"
}

# List available host profile names under config/hosts/*.conf
list_available_hosts() {
    local repo_dir="$1"
    local hosts_dir="${repo_dir}/config/hosts"
    local f name
    local names=()
    if [[ -d "${hosts_dir}" ]]; then
        for f in "${hosts_dir}"/*.conf; do
            [[ -f "${f}" ]] || continue
            name="$(basename "${f}" .conf)"
            names+=("${name}")
        done
    fi
    printf '%s' "${names[*]}"
}

# Load layered host configuration: defaults -> config/common.conf -> config/hosts/<host>.conf
load_host_config() {
    local host_name="$1"
    local repo_dir="$2"
    local common_file="${repo_dir}/config/common.conf"
    local host_file="${repo_dir}/config/hosts/${host_name}.conf"

    if [[ ! -f "${host_file}" ]]; then
        local avail
        avail="$(list_available_hosts "${repo_dir}")"
        log_error "Host profile '${host_name}' not found at ${host_file}. Available hosts: ${avail:-none}"
        return 1
    fi

    reset_config_vars
    if [[ -f "${common_file}" ]]; then
        _parse_config_file "${common_file}" || return 1
    fi
    _parse_config_file "${host_file}" || return 1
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
ENABLE_UKI="${ENABLE_UKI}"
ENABLE_SECURE_BOOT="${ENABLE_SECURE_BOOT}"
SECURE_BOOT_INCLUDE_MS_KEYS="${SECURE_BOOT_INCLUDE_MS_KEYS}"
ENABLE_TPM2_UNLOCK="${ENABLE_TPM2_UNLOCK}"
TPM2_PCRS="${TPM2_PCRS}"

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
ENABLE_SVC_TUI="${ENABLE_SVC_TUI}"
AUDIO_STACK="${AUDIO_STACK}"
GPU_DRIVER="${GPU_DRIVER}"
DESKTOP_ENV="${DESKTOP_ENV}"
DISPLAY_MANAGER="${DISPLAY_MANAGER}"
EXTRA_PACKAGES="${EXTRA_PACKAGES}"

# Host Role, Identity & Optimizations
IS_VM="${IS_VM}"
ENABLE_LAPTOP="${ENABLE_LAPTOP}"
GIT_NAME="${GIT_NAME}"
GIT_EMAIL="${GIT_EMAIL}"
SSH_PASSWORD_AUTH="${SSH_PASSWORD_AUTH}"
SSH_AUTHORIZED_KEYS="${SSH_AUTHORIZED_KEYS}"
ENABLE_OPTIMIZATIONS="${ENABLE_OPTIMIZATIONS}"
ENABLE_FIREWALL="${ENABLE_FIREWALL}"
FIREWALL_TCP_PORTS="${FIREWALL_TCP_PORTS}"
FIREWALL_UDP_PORTS="${FIREWALL_UDP_PORTS}"
ZRAM_PERCENT="${ZRAM_PERCENT}"
EXTRA_FSTAB_ENTRIES="${EXTRA_FSTAB_ENTRIES}"

# Services & Virtualization
ENABLE_TAILSCALE="${ENABLE_TAILSCALE}"
ENABLE_SMARTD="${ENABLE_SMARTD}"
ENABLE_VIRT_MANAGER="${ENABLE_VIRT_MANAGER}"
ENABLE_VIRTUALBOX="${ENABLE_VIRTUALBOX}"
ENABLE_SUNSHINE="${ENABLE_SUNSHINE}"
ENABLE_MOONLIGHT="${ENABLE_MOONLIGHT}"
ENABLE_EASYEFFECTS="${ENABLE_EASYEFFECTS}"
ENABLE_VM_GUEST="${ENABLE_VM_GUEST}"
ENABLE_BLUETOOTH="${ENABLE_BLUETOOTH}"

# Application Groups & Home Provisioning
APP_GROUP_BASE="${APP_GROUP_BASE}"
APP_GROUP_BROWSERS="${APP_GROUP_BROWSERS}"
APP_GROUP_MEDIA="${APP_GROUP_MEDIA}"
APP_GROUP_OFFICE="${APP_GROUP_OFFICE}"
APP_GROUP_COMMS="${APP_GROUP_COMMS}"
APP_GROUP_EDITOR="${APP_GROUP_EDITOR}"
APP_GROUP_DEV="${APP_GROUP_DEV}"
APP_GROUP_GAMING="${APP_GROUP_GAMING}"
APP_GROUP_WORK="${APP_GROUP_WORK}"
APP_GROUP_AI="${APP_GROUP_AI}"
FLATPAK_APPS="${FLATPAK_APPS}"
ENABLE_HOME_CONFIGS="${ENABLE_HOME_CONFIGS}"
WORK_ALIASES="${WORK_ALIASES}"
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

# Normalize TPM2_PCRS for systemd-cryptenroll (e.g. "0,7" -> "0+7")
normalize_tpm2_pcrs_systemd() {
    local pcrs="${1:-7}"
    printf '%s' "${pcrs//,/+}"
}

# Normalize TPM2_PCRS for clevis JSON (e.g. "0+7" -> "0,7")
normalize_tpm2_pcrs_clevis() {
    local pcrs="${1:-7}"
    printf '%s' "${pcrs//\+/,}"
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

    case "${ENABLE_SVC_TUI:-}" in
        yes|no) ;;
        *) _add_err "Invalid ENABLE_SVC_TUI '${ENABLE_SVC_TUI:-}'. Expected: yes | no." ;;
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

    # Validate yes/no feature & app group toggles
    local toggle_key toggle_val
    for toggle_key in \
        ENABLE_UKI ENABLE_SECURE_BOOT SECURE_BOOT_INCLUDE_MS_KEYS ENABLE_TPM2_UNLOCK \
        IS_VM ENABLE_LAPTOP SSH_PASSWORD_AUTH ENABLE_OPTIMIZATIONS ENABLE_FIREWALL \
        ENABLE_TAILSCALE ENABLE_SMARTD ENABLE_VIRT_MANAGER ENABLE_VIRTUALBOX \
        ENABLE_SUNSHINE ENABLE_MOONLIGHT ENABLE_EASYEFFECTS ENABLE_VM_GUEST \
        ENABLE_BLUETOOTH APP_GROUP_BASE APP_GROUP_BROWSERS APP_GROUP_MEDIA \
        APP_GROUP_OFFICE APP_GROUP_COMMS APP_GROUP_EDITOR APP_GROUP_DEV \
        APP_GROUP_GAMING APP_GROUP_WORK APP_GROUP_AI ENABLE_HOME_CONFIGS WORK_ALIASES; do
        toggle_val="${!toggle_key:-}"
        case "${toggle_val}" in
            yes|no) ;;
            *) _add_err "Invalid ${toggle_key} '${toggle_val}'. Expected: yes | no." ;;
        esac
    done

    if [[ ! "${TPM2_PCRS:-}" =~ ^[0-9]+([,+][0-9]+)*$ ]]; then
        _add_err "Invalid TPM2_PCRS '${TPM2_PCRS:-}'. Expected comma- or +-separated PCR indices 0..23 (e.g., 7 or 0+7)."
    else
        local pcr_tok
        local -a pcr_arr=()
        IFS=',+' read -r -a pcr_arr <<< "${TPM2_PCRS}"
        for pcr_tok in "${pcr_arr[@]}"; do
            if (( 10#${pcr_tok} > 23 )); then
                _add_err "Invalid PCR index '${pcr_tok}' in TPM2_PCRS (must be 0..23)."
            fi
        done
    fi

    if [[ "${ZRAM_PERCENT:-auto}" != "auto" ]]; then
        if [[ ! "${ZRAM_PERCENT}" =~ ^[1-9][0-9]*$ ]] || (( ZRAM_PERCENT > 200 )); then
            _add_err "Invalid ZRAM_PERCENT '${ZRAM_PERCENT}'. Expected: auto or integer 1..200."
        fi
    fi

    local port_list port_key port_tok
    for port_key in FIREWALL_TCP_PORTS FIREWALL_UDP_PORTS; do
        port_list="${!port_key:-}"
        if [[ -n "${port_list}" ]]; then
            for port_tok in ${port_list}; do
                if [[ ! "${port_tok}" =~ ^[0-9]+(-[0-9]+)?$ ]]; then
                    _add_err "Invalid port token '${port_tok}' in ${port_key}. Expected port number or range (e.g., 80 or 27031-27036)."
                fi
            done
        fi
    done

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

    # 4. systemd-boot requires glibc (works on both systemd and OpenRC via systemd-utils[boot])
    if [[ "${BOOTLOADER}" == "systemd-boot" ]] && [[ "${LIBC}" == "musl" ]]; then
        _add_err "Incompatible combination: BOOTLOADER=systemd-boot requires LIBC=glibc (unsupported on musl). Use BOOTLOADER=grub with musl."
    fi

    # 7. UKI requires systemd-boot and glibc
    if [[ "${ENABLE_UKI}" == "yes" ]] && [[ "${BOOTLOADER}" != "systemd-boot" ]]; then
        _add_err "Incompatible combination: ENABLE_UKI=yes requires BOOTLOADER=systemd-boot (got BOOTLOADER=${BOOTLOADER})."
    fi
    if [[ "${ENABLE_UKI}" == "yes" ]] && [[ "${LIBC}" == "musl" ]]; then
        _add_err "Incompatible combination: ENABLE_UKI=yes requires LIBC=glibc."
    fi

    # 8. Secure Boot requires UKI
    if [[ "${ENABLE_SECURE_BOOT}" == "yes" ]] && [[ "${ENABLE_UKI}" != "yes" ]]; then
        _add_err "Incompatible combination: ENABLE_SECURE_BOOT=yes requires ENABLE_UKI=yes."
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
    if is_gaming_enabled && [[ "${LIBC}" == "musl" || "${STAGE3_VARIANT}" == "hardened-nomultilib" ]]; then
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

    # TPM2 without root encryption
    if [[ "${ENABLE_TPM2_UNLOCK}" == "yes" ]] && [[ "${ENCRYPT_ROOT}" != "yes" ]]; then
        _add_warn "ENABLE_TPM2_UNLOCK=yes has no effect when ENCRYPT_ROOT=no; TPM2 enrollment will be skipped."
    fi

    # TPM2 without Secure Boot
    if [[ "${ENABLE_TPM2_UNLOCK}" == "yes" ]] && [[ "${ENCRYPT_ROOT}" == "yes" ]] && [[ "${ENABLE_SECURE_BOOT}" != "yes" ]]; then
        _add_warn "ENABLE_TPM2_UNLOCK=yes without ENABLE_SECURE_BOOT=yes provides weaker PCR 7 tamper protection."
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
