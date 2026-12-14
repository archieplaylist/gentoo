#!/usr/bin/env bash
# gentoo-install.sh - Modular Gentoo Linux Installer (amd64 UEFI)
# Hybrid interactive TUI wizard + reusable config file orchestrator

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Source core libraries
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=lib/detect.sh
source "${SCRIPT_DIR}/lib/detect.sh"
# shellcheck source=lib/validate.sh
source "${SCRIPT_DIR}/lib/validate.sh"
# shellcheck source=lib/tui.sh
source "${SCRIPT_DIR}/lib/tui.sh"
# shellcheck source=lib/wizard.sh
source "${SCRIPT_DIR}/lib/wizard.sh"

# Source host step modules
# shellcheck source=steps/01_preflight.sh
source "${SCRIPT_DIR}/steps/01_preflight.sh"
# shellcheck source=steps/02_disk.sh
source "${SCRIPT_DIR}/steps/02_disk.sh"
# shellcheck source=steps/03_stage3.sh
source "${SCRIPT_DIR}/steps/03_stage3.sh"
# shellcheck source=steps/04_portage_prep.sh
source "${SCRIPT_DIR}/steps/04_portage_prep.sh"
# shellcheck source=steps/chroot_runner.sh
source "${SCRIPT_DIR}/steps/chroot_runner.sh"
# shellcheck source=steps/11_finalize.sh
source "${SCRIPT_DIR}/steps/11_finalize.sh"

trap 'on_error $? $LINENO "${BASH_SOURCE[0]}"' ERR

CONFIG_PATH=""
HOST_NAME=""
APPLY_MODE=0
WIZARD_ONLY_PATH=""

usage() {
    local avail_hosts
    avail_hosts="$(list_available_hosts "${SCRIPT_DIR}")"
    cat <<EOF
Gentoo Linux Modular Installer v${INSTALLER_VERSION} (amd64 UEFI)

Usage:
  ./gentoo-install.sh [options]

Options:
  --host <name>          Load layered host profile (config/common.conf + config/hosts/<name>.conf)
                         Available hosts: ${avail_hosts:-none}
  --config <file>        Load standalone configuration from <file> (skip interactive wizard)
  --apply                Live sync mode: apply optimizations, services, apps & dotfiles on current system
                         (skips disk wipe, Stage3, kernel/bootloader, and chroot)
  --wizard-only <file>   Run interactive wizard, export config to <file>, and exit
  --dry-run              Simulate all steps without modifying disks or mounts
  --resume               Resume from the last completed checkpoint
  --yes                  Skip destructive disk confirmation prompt (for unattended runs)
  --log <file>           Write timestamped install log to <file>
  --version              Show version and exit
  -h, --help             Show this help message

Environment Variables (optional for unattended runs; never stored in config files):
  GENTOO_ROOT_PASS       Root password
  GENTOO_USER_PASS       Regular user password
  GENTOO_LUKS_PASS       LUKS2 disk encryption passphrase (when ENCRYPT_ROOT=yes)
  TUI_BACKEND            Force UI backend: dialog | whiptail | ansi
EOF
}

parse_args() {
    while (( $# > 0 )); do
        case "$1" in
            --host)
                [[ $# -ge 2 ]] || die "--host requires a host profile name."
                HOST_NAME="$2"
                shift 2
                ;;
            --config)
                [[ $# -ge 2 ]] || die "--config requires a file path."
                CONFIG_PATH="$2"
                shift 2
                ;;
            --apply)
                APPLY_MODE=1
                shift
                ;;
            --wizard-only)
                [[ $# -ge 2 ]] || die "--wizard-only requires an output file path."
                WIZARD_ONLY_PATH="$2"
                shift 2
                ;;
            --dry-run)
                DRY_RUN=1
                shift
                ;;
            --resume)
                RESUME_MODE=1
                shift
                ;;
            --yes)
                ASSUME_YES=1
                shift
                ;;
            --log)
                [[ $# -ge 2 ]] || die "--log requires a file path."
                LOG_FILE="$2"
                shift 2
                ;;
            --version)
                printf 'gentoo-install.sh %s\n' "${INSTALLER_VERSION}"
                exit 0
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                die "Unknown option: $1 (use --help for usage)"
                ;;
        esac
    done
}

print_summary() {
    local slug effective_dm effective_gpu mode_label active_groups=() grp
    slug="$(resolve_stage3_slug "${INIT_SYSTEM}" "${LIBC}" "${STAGE3_VARIANT}")"
    effective_dm="$(resolve_display_manager "${DESKTOP_ENV}" "${DISPLAY_MANAGER}")"
    effective_gpu="${GPU_DRIVER}"
    [[ "${effective_gpu}" == "auto" ]] && effective_gpu="auto ($(detect_gpu_driver))"

    if [[ "${APPLY_MODE}" -eq 1 ]]; then
        mode_label=$([[ "${DRY_RUN}" -eq 1 ]] && printf 'LIVE APPLY DRY-RUN (no changes)' || printf 'LIVE APPLY (syncing current system)')
    else
        mode_label=$([[ "${DRY_RUN}" -eq 1 ]] && printf 'DRY-RUN (no disk changes)' || printf 'LIVE INSTALL')
    fi

    for grp in base browsers media office comms editor dev gaming work ai; do
        local var="APP_GROUP_${grp^^}"
        if [[ "${!var:-no}" == "yes" ]]; then
            active_groups+=("${grp}")
        fi
    done

    cat <<EOF

${C_BOLD}================ Installation Plan Summary ================${C_RESET}
  Mode            : ${mode_label}$([[ -n "${HOST_NAME}" ]] && printf ' | host_profile=%s' "${HOST_NAME}")
  Target Disk     : ${TARGET_DISK}  $([[ "${APPLY_MODE}" -eq 1 ]] && printf '[IGNORED IN --apply MODE]' || printf '[WILL BE WIPED]')
  Layout          : UEFI GPT | EFI=${EFI_SIZE_MIB}MiB | Swap=${SWAP_TYPE} | Root=${FILESYSTEM} | LUKS2=${ENCRYPT_ROOT}
  Stage3 Profile  : amd64-${slug} (init=${INIT_SYSTEM}, libc=${LIBC}, variant=${STAGE3_VARIANT})
  Binhost         : ${USE_BINHOST} (mirror: ${MIRROR_URL})
  Kernel / Boot   : ${KERNEL_TYPE} / ${BOOTLOADER} (uki=${ENABLE_UKI}, sb=${ENABLE_SECURE_BOOT}, tpm2=${ENABLE_TPM2_UNLOCK}[pcr=${TPM2_PCRS}])
  Identity        : host=${HOSTNAME} | tz=${TIMEZONE} | locale=${LOCALE} | user=${USERNAME} (${PRIV_ESC})
  Network / Audio : ${NETWORK_MANAGER} (ssh=${ENABLE_SSH}, fw=${ENABLE_FIREWALL}) | audio=${AUDIO_STACK}
  Services        : printing=${ENABLE_PRINTING} | docker=${ENABLE_DOCKER_ROOTLESS} | tailscale=${ENABLE_TAILSCALE} | virt=${ENABLE_VIRT_MANAGER} | vbox=${ENABLE_VIRTUALBOX} | sunshine=${ENABLE_SUNSHINE}
  Extras          : flatpak=${ENABLE_FLATPAK} | pkg_tui=${ENABLE_PKG_TUI} | opts=${ENABLE_OPTIMIZATIONS} | home=${ENABLE_HOME_CONFIGS} | vm=${IS_VM}
  App Groups      : ${active_groups[*]:-none}
  Graphics / DE   : gpu=${effective_gpu} | de=${DESKTOP_ENV} | dm=${effective_dm}
  Log File        : ${LOG_FILE}
${C_BOLD}===========================================================${C_RESET}
EOF
}

confirm_destructive_action() {
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log_info "[DRY-RUN] Skipping destructive disk confirmation."
        return 0
    fi
    if [[ "${ASSUME_YES}" -eq 1 ]]; then
        log_warn "--yes supplied: proceeding without interactive disk wipe confirmation."
        return 0
    fi

    printf '\n%s%sWARNING: ALL DATA ON %s WILL BE PERMANENTLY DESTROYED!%s\n' \
        "${C_BOLD}" "${C_RED}" "${TARGET_DISK}" "${C_RESET}"
    local typed
    read -r -p "Type the exact disk path (${TARGET_DISK}) to confirm: " typed
    if [[ "${typed}" != "${TARGET_DISK}" ]]; then
        die "Confirmation mismatch ('${typed}' != '${TARGET_DISK}'). Aborting safely."
    fi
}

main() {
    parse_args "$@"

    log_info "Gentoo Linux Installer v${INSTALLER_VERSION} started (log: ${LOG_FILE})"

    # 1. Load config or launch interactive wizard
    if [[ -n "${HOST_NAME}" && -n "${CONFIG_PATH}" ]]; then
        die "Cannot combine --host and --config. Use one or the other."
    elif [[ -n "${WIZARD_ONLY_PATH}" ]]; then
        run_wizard "${WIZARD_ONLY_PATH}"
        if ! validate_config; then
            print_validation_report
            die "Generated configuration failed validation."
        fi
        print_validation_report
        log_ok "Wizard finished. Run './gentoo-install.sh --config ${WIZARD_ONLY_PATH}' when ready."
        exit 0
    elif [[ -n "${HOST_NAME}" ]]; then
        log_info "Loading layered host profile '${HOST_NAME}'..."
        load_host_config "${HOST_NAME}" "${SCRIPT_DIR}" || die "Failed to load host profile '${HOST_NAME}'."
    elif [[ -n "${CONFIG_PATH}" ]]; then
        log_info "Loading configuration from ${CONFIG_PATH}..."
        load_config_file "${CONFIG_PATH}" || die "Failed to parse configuration file."
    else
        [[ "${APPLY_MODE}" -eq 1 ]] && die "--apply requires --host <name> or --config <file>."
        run_wizard "./gentoo-install.conf"
    fi

    # 2. Validate configuration & compatibility matrix
    if ! validate_config; then
        print_validation_report
        die "Configuration validation failed. Fix the errors above and retry."
    fi
    print_validation_report

    # 3. Review summary
    print_summary

    # Live --apply mode: sync packages, optimizations, services & dotfiles directly on /
    if [[ "${APPLY_MODE}" -eq 1 ]]; then
        if [[ "${DRY_RUN}" -eq 0 ]] && [[ "$(id -u)" -ne 0 ]]; then
            die "--apply must be run as root (or use --dry-run to preview)."
        fi
        if [[ "${RESUME_MODE}" -eq 0 ]] && [[ "${DRY_RUN}" -eq 0 ]]; then
            rm -f "${STATE_FILE}"
        fi
        run_apply_steps "${SCRIPT_DIR}"
        log_ok "Live apply completed for host '${HOSTNAME}'."
        exit 0
    fi

    # Fresh install confirmation & secrets
    confirm_destructive_action

    # 4. Collect passwords securely (not stored in config files)
    prompt_missing_secrets

    # 5. Reset checkpoint file unless --resume is active
    if [[ "${RESUME_MODE}" -eq 0 ]] && [[ "${DRY_RUN}" -eq 0 ]]; then
        rm -f "${STATE_FILE}"
    fi

    # 6. Execute Host Phase (steps 01..04)
    compute_partition_paths
    run_step "01_preflight"    "Preflight host checks"              step_01_preflight
    run_step "02_disk"         "Partition, encrypt & mount disk"    step_02_disk
    run_step "03_stage3"       "Download, verify & extract Stage3"  step_03_stage3
    run_step "04_portage_prep" "Generate make.conf, fstab & mounts" step_04_portage_prep

    # 7. Execute Chroot Phase (steps 05..10)
    enter_chroot_phase "${SCRIPT_DIR}"

    # 8. Finalize & Unmount (step 11)
    run_step "11_finalize"     "Finalize & unmount target system"   step_11_finalize
}

main "$@"
