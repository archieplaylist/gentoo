#!/usr/bin/env bash
# steps/11_finalize.sh - Persist audit trail, unmount target filesystems, close LUKS, show summary

step_11_finalize() {
    # Archive sanitized config and install log onto the newly installed system
    local archive_dir="${MOUNTPOINT}/root/gentoo-install"
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log_info "[DRY-RUN] Would archive config and log to ${archive_dir}"
        log_info "[DRY-RUN] Would unmount ${MOUNTPOINT} recursively and close LUKS mapping if active."
    else
        run_cmd mkdir -p "${archive_dir}"
        save_config_file "${archive_dir}/gentoo-install.conf"
        if [[ -f "${LOG_FILE}" ]]; then
            cp "${LOG_FILE}" "${archive_dir}/install.log" || true
        fi
        # Clean temporary installer staging directory inside target
        rm -rf "${MOUNTPOINT}/var/lib/gentoo-installer"

        # Unmount filesystems cleanly
        log_info "Unmounting ${MOUNTPOINT}..."
        sync
        umount -R "${MOUNTPOINT}" || umount -l -R "${MOUNTPOINT}"

        if [[ "${ENCRYPT_ROOT}" == "yes" ]] && [[ -e /dev/mapper/cryptroot ]]; then
            log_info "Closing LUKS2 mapping cryptroot..."
            cryptsetup close cryptroot
        fi

        if [[ "${SWAP_TYPE}" == "partition" ]] && [[ -n "${PART_SWAP:-}" ]]; then
            swapoff "${PART_SWAP}" 2>/dev/null || true
        fi
    fi

    cat <<EOF

${C_GREEN}${C_BOLD}======================================================================
  Gentoo Linux Installation Complete!
======================================================================${C_RESET}
  Target Disk     : ${TARGET_DISK} (${FILESYSTEM}, LUKS2=${ENCRYPT_ROOT})
  Profile         : amd64 / ${LIBC} / ${INIT_SYSTEM} / ${STAGE3_VARIANT}
  Kernel / Boot   : ${KERNEL_TYPE} / ${BOOTLOADER} (UEFI)
  Desktop / DM    : ${DESKTOP_ENV} / $(resolve_display_manager "${DESKTOP_ENV}" "${DISPLAY_MANAGER}")
  Hostname / User : ${HOSTNAME} / ${USERNAME} (${PRIV_ESC})
  Install Log     : ${LOG_FILE}

  You can now remove the installation media and reboot:
    reboot
EOF
}
