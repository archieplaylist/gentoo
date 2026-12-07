#!/usr/bin/env bash
# steps/01_preflight.sh - Host preflight checks (UEFI, root, tools, network, clock)

step_01_preflight() {
    # Root privilege check (skipped in dry-run)
    if [[ "${DRY_RUN}" -eq 0 ]] && [[ "$(id -u)" -ne 0 ]]; then
        die "This installer must be run as root (or use --dry-run to simulate)."
    fi

    # Architecture check
    local arch
    arch="$(uname -m 2>/dev/null || printf 'x86_64')"
    if [[ "${DRY_RUN}" -eq 0 ]] && [[ "${arch}" != "x86_64" ]]; then
        die "Unsupported architecture '${arch}'. This installer targets amd64 (x86_64)."
    fi

    # UEFI boot check
    if ! is_uefi_boot; then
        if [[ "${DRY_RUN}" -eq 1 ]]; then
            log_warn "[DRY-RUN] Host is not booted in UEFI mode (ignored in dry-run)."
        else
            die "System is not booted in UEFI mode (/sys/firmware/efi not found). Boot the live ISO in UEFI mode."
        fi
    else
        log_ok "UEFI boot mode confirmed."
    fi

    # Target disk existence check
    if [[ "${DRY_RUN}" -eq 0 ]] && [[ ! -b "${TARGET_DISK}" ]]; then
        die "Target disk is not a valid block device: ${TARGET_DISK}"
    fi

    # Required live environment binaries
    if [[ "${DRY_RUN}" -eq 0 ]]; then
        local tool
        local required=(mkfs.fat tar blkid mount umount chroot)
        if command -v sgdisk >/dev/null 2>&1; then
            required+=(sgdisk)
        else
            required+=(parted)
        fi
        if command -v curl >/dev/null 2>&1; then
            required+=(curl)
        else
            required+=(wget)
        fi
        if [[ "${FILESYSTEM}" == "btrfs" ]]; then
            required+=(mkfs.btrfs btrfs)
        elif [[ "${FILESYSTEM}" == "xfs" ]]; then
            required+=(mkfs.xfs)
        else
            required+=(mkfs.ext4)
        fi
        if [[ "${ENCRYPT_ROOT}" == "yes" ]]; then
            required+=(cryptsetup)
        fi
        if [[ "${SWAP_TYPE}" == "partition" ]]; then
            required+=(mkswap swapon)
        fi

        for tool in "${required[@]}"; do
            require_cmd "${tool}"
        done
        log_ok "All required live-environment tools are available."
    else
        log_info "[DRY-RUN] Skipping live binary checks."
    fi

    # Network connectivity check
    if [[ "${DRY_RUN}" -eq 0 ]]; then
        log_info "Checking connectivity to ${MIRROR_URL}..."
        if command -v curl >/dev/null 2>&1; then
            curl -fsI --connect-timeout 10 "${MIRROR_URL}" >/dev/null \
                || die "Cannot reach mirror: ${MIRROR_URL}. Configure networking first."
        else
            wget --spider --timeout=10 -q "${MIRROR_URL}" \
                || die "Cannot reach mirror: ${MIRROR_URL}. Configure networking first."
        fi
        log_ok "Mirror reachable: ${MIRROR_URL}"
    else
        log_info "[DRY-RUN] Would verify connectivity to ${MIRROR_URL}"
    fi

    # Clock synchronization
    if [[ "${DRY_RUN}" -eq 0 ]]; then
        if command -v chronyd >/dev/null 2>&1; then
            log_info "Synchronizing clock via chronyd..."
            run_cmd chronyd -q || log_warn "chronyd sync returned non-zero; continuing with current clock."
        elif command -v ntpd >/dev/null 2>&1; then
            log_info "Synchronizing clock via ntpd..."
            run_cmd ntpd -gq || log_warn "ntpd sync returned non-zero; continuing with current clock."
        else
            log_warn "Neither chronyd nor ntpd found; ensure system date is accurate ($(date -u))."
        fi
    else
        log_info "[DRY-RUN] Would synchronize system clock via chronyd/ntpd."
    fi
}
