#!/usr/bin/env bash
# scripts/test-vm.sh - Launch a disposable QEMU/KVM UEFI VM for manual Gentoo installer testing
#
# Usage:
#   ./scripts/test-vm.sh /path/to/install-amd64-minimal-*.iso [disk.qcow2]
#
# Inside the VM, mount the installer repo via 9p:
#   mkdir -p /mnt/installer && mount -t 9p -o trans=virtio installer /mnt/installer
#   cd /mnt/installer && ./gentoo-install.sh

set -euo pipefail

ISO_PATH="${1:-}"
DISK_PATH="${2:-/tmp/gentoo-test-vm.qcow2}"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ -z "${ISO_PATH}" ]] || [[ ! -f "${ISO_PATH}" ]]; then
    echo "Usage: $0 <path-to-gentoo-live.iso> [disk.qcow2]" >&2
    exit 1
fi

command -v qemu-system-x86_64 >/dev/null 2>&1 || { echo "qemu-system-x86_64 not found." >&2; exit 1; }
command -v qemu-img >/dev/null 2>&1 || { echo "qemu-img not found." >&2; exit 1; }

# Locate OVMF UEFI firmware
OVMF_CODE=""
for candidate in \
    /usr/share/edk2/x64/OVMF_CODE.4m.fd \
    /usr/share/edk2/x64/OVMF_CODE.fd \
    /usr/share/OVMF/OVMF_CODE_4M.fd \
    /usr/share/OVMF/OVMF_CODE.fd \
    /usr/share/edk2-ovmf/x64/OVMF_CODE.fd; do
    if [[ -f "${candidate}" ]]; then
        OVMF_CODE="${candidate}"
        break
    fi
done

if [[ -z "${OVMF_CODE}" ]]; then
    echo "Could not locate OVMF UEFI firmware (install edk2-ovmf / ovmf)." >&2
    exit 1
fi

if [[ ! -f "${DISK_PATH}" ]]; then
    echo "Creating 32G virtual disk: ${DISK_PATH}"
    qemu-img create -f qcow2 "${DISK_PATH}" 32G
fi

KVM_ARGS=()
if [[ -w /dev/kvm ]]; then
    KVM_ARGS=(-enable-kvm -cpu host)
else
    KVM_ARGS=(-cpu max)
fi

echo "Launching UEFI VM..."
echo "Inside the live ISO, mount this repo with:"
echo "  mkdir -p /mnt/installer && mount -t 9p -o trans=virtio installer /mnt/installer"

exec qemu-system-x86_64 \
    "${KVM_ARGS[@]}" \
    -m 4096 \
    -smp 4 \
    -drive "if=pflash,format=raw,readonly=on,file=${OVMF_CODE}" \
    -drive "file=${DISK_PATH},if=virtio,format=qcow2" \
    -cdrom "${ISO_PATH}" \
    -boot order=dc \
    -nic user,model=virtio-net-pci \
    -virtfs "local,path=${REPO_DIR},mount_tag=installer,security_model=none,readonly=on" \
    -vga virtio \
    -display default
