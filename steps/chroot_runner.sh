#!/usr/bin/env bash
# steps/chroot_runner.sh - Stages installer inside /mnt/gentoo and executes chroot steps 05..10

CHROOT_WORKDIR="/var/lib/gentoo-installer"

# Run chroot steps 05..10 (invoked inside chroot, or directly in --dry-run mode)
run_chroot_steps() {
    local base_dir="$1"

    # Source step modules
    # shellcheck source=steps/05_portage_sync.sh
    source "${base_dir}/steps/05_portage_sync.sh"
    # shellcheck source=steps/06_system_base.sh
    source "${base_dir}/steps/06_system_base.sh"
    # shellcheck source=steps/07_kernel.sh
    source "${base_dir}/steps/07_kernel.sh"
    # shellcheck source=steps/08_bootloader.sh
    source "${base_dir}/steps/08_bootloader.sh"
    # shellcheck source=steps/09_network_audio.sh
    source "${base_dir}/steps/09_network_audio.sh"
    # shellcheck source=steps/10_desktop.sh
    source "${base_dir}/steps/10_desktop.sh"
    # shellcheck source=steps/10b_optimizations.sh
    source "${base_dir}/steps/10b_optimizations.sh"
    # shellcheck source=steps/10c_apps_home.sh
    source "${base_dir}/steps/10c_apps_home.sh"

    export INSTALLER_ASSETS_DIR="${base_dir}/assets"

    run_step "05_portage_sync"    "Sync Portage tree, profile & @world"        step_05_portage_sync
    run_step "06_system_base"     "Configure locale, timezone, users & fw"     step_06_system_base
    run_step "07_kernel"          "Install distribution kernel & dracut"       step_07_kernel
    run_step "08_bootloader"      "Install & configure UEFI bootloader"        step_08_bootloader
    run_step "09_network_audio"   "Configure networking, audio & services"     step_09_network_audio
    run_step "10_desktop"         "Install GPU drivers & desktop stack"        step_10_desktop
    run_step "10b_optimizations"  "Apply system optimizations & services"      step_10b_optimizations
    run_step "10c_apps_home"      "Install app groups, flatpaks & home config" step_10c_apps_home
}

# Live re-apply mode (--apply): sync services, desktop, optimizations, app groups, and dotfiles on /
run_apply_steps() {
    local base_dir="$1"

    # shellcheck source=steps/05_portage_sync.sh
    source "${base_dir}/steps/05_portage_sync.sh"
    # shellcheck source=steps/09_network_audio.sh
    source "${base_dir}/steps/09_network_audio.sh"
    # shellcheck source=steps/10_desktop.sh
    source "${base_dir}/steps/10_desktop.sh"
    # shellcheck source=steps/10b_optimizations.sh
    source "${base_dir}/steps/10b_optimizations.sh"
    # shellcheck source=steps/10c_apps_home.sh
    source "${base_dir}/steps/10c_apps_home.sh"

    export CHROOT_WORKDIR="${base_dir}"
    export INSTALLER_ASSETS_DIR="${base_dir}/assets"

    run_step "apply_network_audio" "Sync networking, zram, audio & printing"    step_09_network_audio
    run_step "apply_desktop"       "Sync GPU, desktop, gaming, docker & flatpak" step_10_desktop
    run_step "apply_optimizations" "Sync system optimizations & services"       step_10b_optimizations
    run_step "apply_apps_home"     "Sync app groups, flatpaks & home config"    step_10c_apps_home
}

enter_chroot_phase() {
    local script_dir="$1"

    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log_info "[DRY-RUN] Simulating chroot phase (steps 05..10) in-process..."
        run_chroot_steps "${script_dir}"
        return 0
    fi

    # Ensure partition paths are populated even when 02_disk/04_portage_prep were skipped via --resume
    compute_partition_paths

    local target_dir="${MOUNTPOINT}${CHROOT_WORKDIR}"
    run_cmd mkdir -p "${target_dir}"
    run_cmd cp -r "${script_dir}/lib" "${script_dir}/steps" "${target_dir}/"
    if [[ -d "${script_dir}/gpkg" ]]; then
        run_cmd cp -r "${script_dir}/gpkg" "${target_dir}/"
    fi
    if [[ -d "${script_dir}/gsvc" ]]; then
        run_cmd cp -r "${script_dir}/gsvc" "${target_dir}/"
    fi
    if [[ -d "${script_dir}/assets" ]]; then
        run_cmd cp -r "${script_dir}/assets" "${target_dir}/"
    fi

    # Persist sanitized config and current checkpoint state (preserve chroot checkpoints on --resume)
    save_config_file "${target_dir}/install.conf"
    if [[ "${RESUME_MODE}" -eq 1 ]] && [[ -f "${target_dir}/state" ]] && [[ -f "${STATE_FILE}" ]]; then
        local merged_state
        merged_state="$(awk '!seen[$0]++' "${STATE_FILE}" "${target_dir}/state")"
        printf '%s\n' "${merged_state}" > "${target_dir}/state"
    elif [[ -f "${STATE_FILE}" ]]; then
        cp "${STATE_FILE}" "${target_dir}/state"
    else
        touch "${target_dir}/state"
    fi

    # Write temporary secrets file (0600, shredded right after user/root setup)
    local secrets_file="${target_dir}/secrets.env"
    (
        umask 077
        {
            printf 'GENTOO_ROOT_PASS=%q\n' "${GENTOO_ROOT_PASS:-}"
            printf 'GENTOO_USER_PASS=%q\n' "${GENTOO_USER_PASS:-}"
        } > "${secrets_file}"
    )

    # Create inner chroot entrypoint script
    cat > "${target_dir}/run-in-chroot.sh" <<EOF
#!/usr/bin/env bash
set -Eeuo pipefail
source /etc/profile
export PS1="(chroot) \${PS1:-}"

export DRY_RUN=0
export RESUME_MODE="${RESUME_MODE}"
export LOG_FILE="${CHROOT_WORKDIR}/chroot.log"
export STATE_FILE="${CHROOT_WORKDIR}/state"
export PART_EFI="${PART_EFI}"
export PART_SWAP="${PART_SWAP:-}"
export PART_ROOT="${PART_ROOT}"
export ROOT_MAPPER_DEV="${ROOT_MAPPER_DEV}"
export CHROOT_SECRETS_FILE="${CHROOT_WORKDIR}/secrets.env"

source "${CHROOT_WORKDIR}/lib/common.sh"
source "${CHROOT_WORKDIR}/lib/detect.sh"
source "${CHROOT_WORKDIR}/lib/validate.sh"
source "${CHROOT_WORKDIR}/steps/chroot_runner.sh"

trap 'on_error \$? \$LINENO "\${BASH_SOURCE[0]}"' ERR

load_config_file "${CHROOT_WORKDIR}/install.conf"
if [[ -f "\${CHROOT_SECRETS_FILE}" ]]; then
    # shellcheck disable=SC1090
    source "\${CHROOT_SECRETS_FILE}"
fi

run_chroot_steps "${CHROOT_WORKDIR}"
EOF
    chmod 0755 "${target_dir}/run-in-chroot.sh"

    log_info "Entering chroot at ${MOUNTPOINT}..."
    local rc=0
    chroot "${MOUNTPOINT}" /bin/bash "${CHROOT_WORKDIR}/run-in-chroot.sh" || rc=$?

    # Sync back checkpoint state and append chroot log to host log
    if [[ -f "${target_dir}/state" ]]; then
        cp "${target_dir}/state" "${STATE_FILE}"
    fi
    if [[ -f "${target_dir}/chroot.log" ]]; then
        cat "${target_dir}/chroot.log" >> "${LOG_FILE}" 2>/dev/null || true
    fi
    # Ensure secrets file is gone even on failure
    rm -f "${secrets_file}"

    return "${rc}"
}
