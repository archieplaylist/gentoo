#!/usr/bin/env bash
# steps/02_disk.sh - GPT partitioning, optional LUKS2 encryption, ext4/Btrfs/XFS formatting & mounting

# Exports partition device paths for subsequent steps:
#   PART_EFI, PART_SWAP (optional), PART_ROOT, ROOT_MAPPER_DEV
compute_partition_paths() {
    PART_EFI="$(part_path "${TARGET_DISK}" 1)"
    if [[ "${SWAP_TYPE}" == "partition" ]]; then
        PART_SWAP="$(part_path "${TARGET_DISK}" 2)"
        PART_ROOT="$(part_path "${TARGET_DISK}" 3)"
    else
        PART_SWAP=""
        PART_ROOT="$(part_path "${TARGET_DISK}" 2)"
    fi

    if [[ "${ENCRYPT_ROOT}" == "yes" ]]; then
        ROOT_MAPPER_DEV="/dev/mapper/cryptroot"
    else
        ROOT_MAPPER_DEV="${PART_ROOT}"
    fi
    export PART_EFI PART_SWAP PART_ROOT ROOT_MAPPER_DEV
}

step_02_disk() {
    compute_partition_paths

    # Safety unmount if re-running cleanly
    if [[ "${DRY_RUN}" -eq 0 ]]; then
        mountpoint -q "${MOUNTPOINT}" && umount -R "${MOUNTPOINT}" || true
        [[ -e /dev/mapper/cryptroot ]] && cryptsetup close cryptroot || true
        [[ -n "${PART_SWAP}" ]] && swapoff "${PART_SWAP}" 2>/dev/null || true
    fi

    log_info "Partitioning ${TARGET_DISK} (GPT/UEFI: EFI=${EFI_SIZE_MIB}MiB, SWAP=${SWAP_TYPE}, FS=${FILESYSTEM}, LUKS2=${ENCRYPT_ROOT})"

    if command -v wipefs >/dev/null 2>&1 || [[ "${DRY_RUN}" -eq 1 ]]; then
        run_cmd wipefs -a "${TARGET_DISK}"
    fi

    if command -v sgdisk >/dev/null 2>&1 || [[ "${DRY_RUN}" -eq 1 ]]; then
        run_cmd sgdisk --zap-all "${TARGET_DISK}"
        run_cmd sgdisk -n "1:0:+${EFI_SIZE_MIB}M" -t 1:ef00 -c 1:EFI "${TARGET_DISK}"
        if [[ "${SWAP_TYPE}" == "partition" ]]; then
            run_cmd sgdisk -n "2:0:+${SWAP_SIZE_GIB}G" -t 2:8200 -c 2:SWAP "${TARGET_DISK}"
            run_cmd sgdisk -n "3:0:0" -t 3:8300 -c 3:GENTOO_ROOT "${TARGET_DISK}"
        else
            run_cmd sgdisk -n "2:0:0" -t 2:8300 -c 2:GENTOO_ROOT "${TARGET_DISK}"
        fi
    else
        local efi_end=$(( EFI_SIZE_MIB + 1 ))
        run_cmd parted -s "${TARGET_DISK}" mklabel gpt
        run_cmd parted -s "${TARGET_DISK}" mkpart EFI fat32 1MiB "${efi_end}MiB"
        run_cmd parted -s "${TARGET_DISK}" set 1 esp on
        if [[ "${SWAP_TYPE}" == "partition" ]]; then
            local swap_end=$(( efi_end + SWAP_SIZE_GIB * 1024 ))
            run_cmd parted -s "${TARGET_DISK}" mkpart SWAP linux-swap "${efi_end}MiB" "${swap_end}MiB"
            run_cmd parted -s "${TARGET_DISK}" mkpart GENTOO_ROOT "${swap_end}MiB" 100%
        else
            run_cmd parted -s "${TARGET_DISK}" mkpart GENTOO_ROOT "${efi_end}MiB" 100%
        fi
    fi

    if [[ "${DRY_RUN}" -eq 0 ]]; then
        partprobe "${TARGET_DISK}" 2>/dev/null || true
        udevadm settle 2>/dev/null || sleep 2
    fi

    # Format EFI System Partition
    run_cmd mkfs.fat -F 32 -n EFI "${PART_EFI}"

    # Format optional swap partition
    if [[ "${SWAP_TYPE}" == "partition" ]]; then
        run_cmd mkswap -L SWAP "${PART_SWAP}"
        run_cmd swapon "${PART_SWAP}"
    fi

    # Optional LUKS2 encryption on root partition
    if [[ "${ENCRYPT_ROOT}" == "yes" ]]; then
        # systemd-boot + UKI keeps /efi unencrypted and unlocks root in dracut, allowing argon2id.
        # GRUB2's LUKS2 cryptodisk module requires PBKDF2 (cannot unlock argon2id on GRUB 2.12).
        local luks_pbkdf="argon2id"
        if [[ "${BOOTLOADER:-grub}" == "grub" ]]; then
            luks_pbkdf="pbkdf2"
        fi
        log_info "Formatting ${PART_ROOT} with LUKS2 (pbkdf=${luks_pbkdf})..."
        if [[ "${DRY_RUN}" -eq 1 ]]; then
            log_info "[DRY-RUN] cryptsetup luksFormat --type luks2 --pbkdf ${luks_pbkdf} --batch-mode ${PART_ROOT}"
            log_info "[DRY-RUN] cryptsetup open ${PART_ROOT} cryptroot"
        else
            printf '%s' "${GENTOO_LUKS_PASS}" | cryptsetup luksFormat \
                --type luks2 \
                --cipher aes-xts-plain64 \
                --key-size 512 \
                --hash sha512 \
                --pbkdf "${luks_pbkdf}" \
                --batch-mode \
                "${PART_ROOT}" -
            printf '%s' "${GENTOO_LUKS_PASS}" | cryptsetup open "${PART_ROOT}" cryptroot -
        fi
    fi

    # Format and mount root filesystem
    run_cmd mkdir -p "${MOUNTPOINT}"

    if [[ "${FILESYSTEM}" == "btrfs" ]]; then
        run_cmd mkfs.btrfs -f -L GENTOO "${ROOT_MAPPER_DEV}"
        run_cmd mount "${ROOT_MAPPER_DEV}" "${MOUNTPOINT}"

        local subvol
        for subvol in @ @home @var_log @var_cache @snapshots; do
            run_cmd btrfs subvolume create "${MOUNTPOINT}/${subvol}"
        done
        run_cmd umount "${MOUNTPOINT}"

        local btrfs_opts="noatime,compress=zstd:1,space_cache=v2"
        run_cmd mount -o "${btrfs_opts},subvol=@" "${ROOT_MAPPER_DEV}" "${MOUNTPOINT}"
        run_cmd mkdir -p "${MOUNTPOINT}/home" "${MOUNTPOINT}/var/log" "${MOUNTPOINT}/var/cache" "${MOUNTPOINT}/.snapshots"
        run_cmd mount -o "${btrfs_opts},subvol=@home" "${ROOT_MAPPER_DEV}" "${MOUNTPOINT}/home"
        run_cmd mount -o "${btrfs_opts},subvol=@var_log" "${ROOT_MAPPER_DEV}" "${MOUNTPOINT}/var/log"
        run_cmd mount -o "${btrfs_opts},subvol=@var_cache" "${ROOT_MAPPER_DEV}" "${MOUNTPOINT}/var/cache"
        run_cmd mount -o "${btrfs_opts},subvol=@snapshots" "${ROOT_MAPPER_DEV}" "${MOUNTPOINT}/.snapshots"
    elif [[ "${FILESYSTEM}" == "xfs" ]]; then
        run_cmd mkfs.xfs -f -L GENTOO "${ROOT_MAPPER_DEV}"
        run_cmd mount "${ROOT_MAPPER_DEV}" "${MOUNTPOINT}"
    else
        run_cmd mkfs.ext4 -F -L GENTOO "${ROOT_MAPPER_DEV}"
        run_cmd mount "${ROOT_MAPPER_DEV}" "${MOUNTPOINT}"
    fi

    # Mount EFI System Partition at /efi
    run_cmd mkdir -p "${MOUNTPOINT}/efi"
    run_cmd mount -o umask=0077 "${PART_EFI}" "${MOUNTPOINT}/efi"

    log_ok "Disk layout formatted and mounted at ${MOUNTPOINT}."
}
