#!/usr/bin/env bash
# steps/07_kernel.sh - Configure installkernel + dracut and install distribution kernel

step_07_kernel() {
    # Configure sys-kernel/installkernel USE flags for dracut + chosen bootloader
    local ik_flags="dracut"
    if [[ "${BOOTLOADER}" == "grub" ]]; then
        ik_flags="dracut grub"
    elif [[ "${BOOTLOADER}" == "systemd-boot" ]]; then
        ik_flags="dracut systemd-boot"
    fi
    write_target_file "/etc/portage/package.use/installkernel" "sys-kernel/installkernel ${ik_flags}" 0644

    # Configure dracut modules & filesystems for LUKS2 / Btrfs / XFS
    local dracut_modules=()
    [[ "${ENCRYPT_ROOT}" == "yes" ]] && dracut_modules+=(crypt dm rootfs-block)
    [[ "${FILESYSTEM}" == "btrfs" ]] && dracut_modules+=(btrfs)

    local dracut_conf='hostonly="yes"'
    if (( ${#dracut_modules[@]} > 0 )); then
        dracut_conf+=$'\n'"add_dracutmodules+=\" ${dracut_modules[*]} \""
    fi
    if [[ "${FILESYSTEM}" == "xfs" ]]; then
        dracut_conf+=$'\n''filesystems+=" xfs "'
    fi
    write_target_file "/etc/dracut.conf.d/10-gentoo-installer.conf" "${dracut_conf}" 0644

    log_info "Installing sys-kernel/installkernel and sys-kernel/${KERNEL_TYPE}..."
    run_cmd emerge --noreplace sys-kernel/installkernel "sys-kernel/${KERNEL_TYPE}"
}
