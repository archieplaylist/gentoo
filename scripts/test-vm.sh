#!/usr/bin/env bash
# scripts/test-vm.sh - Launch a disposable QEMU/KVM UEFI VM for manual Gentoo installer testing
#
# Usage:
#   ./scripts/test-vm.sh [--secure-boot] [--tpm2] /path/to/install-amd64-minimal-*.iso [disk.qcow2]
#
# Inside the VM, mount the installer repo via 9p:
#   mkdir -p /mnt/installer && mount -t 9p -o trans=virtio installer /mnt/installer
#   cd /mnt/installer && ./gentoo-install.sh

set -euo pipefail

ENABLE_VM_SECURE_BOOT="${ENABLE_VM_SECURE_BOOT:-0}"
ENABLE_VM_TPM2="${ENABLE_VM_TPM2:-0}"
ISO_PATH=""
DISK_PATH="/tmp/gentoo-test-vm.qcow2"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

usage() {
    echo "Usage: $0 [--secure-boot] [--tpm2] <path-to-gentoo-live.iso> [disk.qcow2]" >&2
    exit 1
}

positional=()
while (( $# > 0 )); do
    case "$1" in
        --secure-boot) ENABLE_VM_SECURE_BOOT=1; shift ;;
        --tpm2)        ENABLE_VM_TPM2=1; shift ;;
        -h|--help)     usage ;;
        --)            shift; positional+=("$@"); break ;;
        -*)            echo "Unknown option: $1" >&2; usage ;;
        *)             positional+=("$1"); shift ;;
    esac
done

ISO_PATH="${positional[0]:-}"
if (( ${#positional[@]} >= 2 )); then
    DISK_PATH="${positional[1]}"
fi

if [[ -z "${ISO_PATH}" ]] || [[ ! -f "${ISO_PATH}" ]]; then
    usage
fi

command -v qemu-system-x86_64 >/dev/null 2>&1 || { echo "qemu-system-x86_64 not found." >&2; exit 1; }
command -v qemu-img >/dev/null 2>&1 || { echo "qemu-img not found." >&2; exit 1; }

# Locate OVMF UEFI firmware (secboot variant when --secure-boot is requested)
OVMF_CODE=""
OVMF_VARS_SRC=""
if [[ "${ENABLE_VM_SECURE_BOOT}" -eq 1 ]]; then
    for candidate in \
        /usr/share/edk2/x64/OVMF_CODE.secboot.4m.fd \
        /usr/share/edk2/x64/OVMF_CODE.secboot.fd \
        /usr/share/OVMF/OVMF_CODE_4M.secboot.fd \
        /usr/share/OVMF/OVMF_CODE.secboot.fd \
        /usr/share/edk2-ovmf/x64/OVMF_CODE.secboot.fd; do
        if [[ -f "${candidate}" ]]; then
            OVMF_CODE="${candidate}"
            break
        fi
    done
    for candidate in \
        /usr/share/edk2/x64/OVMF_VARS.4m.fd \
        /usr/share/edk2/x64/OVMF_VARS.fd \
        /usr/share/OVMF/OVMF_VARS_4M.fd \
        /usr/share/OVMF/OVMF_VARS.fd \
        /usr/share/edk2-ovmf/x64/OVMF_VARS.fd; do
        if [[ -f "${candidate}" ]]; then
            OVMF_VARS_SRC="${candidate}"
            break
        fi
    done
    if [[ -z "${OVMF_CODE}" || -z "${OVMF_VARS_SRC}" ]]; then
        echo "Could not locate OVMF Secure Boot firmware + VARS (install edk2-ovmf / ovmf)." >&2
        exit 1
    fi
else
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

EXTRA_QEMU_ARGS=()
if [[ "${ENABLE_VM_SECURE_BOOT}" -eq 1 ]]; then
    OVMF_VARS_VM="${DISK_PATH}.OVMF_VARS.fd"
    if [[ ! -f "${OVMF_VARS_VM}" ]]; then
        cp "${OVMF_VARS_SRC}" "${OVMF_VARS_VM}"
    fi
    EXTRA_QEMU_ARGS+=(
        -machine "q35,smm=on"
        -global "driver=cfi.pflash01,property=secure,value=on"
        -drive "if=pflash,format=raw,unit=0,readonly=on,file=${OVMF_CODE}"
        -drive "if=pflash,format=raw,unit=1,file=${OVMF_VARS_VM}"
    )
else
    EXTRA_QEMU_ARGS+=(
        -drive "if=pflash,format=raw,readonly=on,file=${OVMF_CODE}"
    )
fi

SWTPM_PID=""
cleanup() {
    if [[ -n "${SWTPM_PID}" ]] && kill -0 "${SWTPM_PID}" 2>/dev/null; then
        kill "${SWTPM_PID}" 2>/dev/null || true
    fi
}
trap cleanup EXIT

if [[ "${ENABLE_VM_TPM2}" -eq 1 ]]; then
    command -v swtpm >/dev/null 2>&1 || { echo "swtpm not found (install app-crypt/swtpm / swtpm for --tpm2)." >&2; exit 1; }
    TPM_STATE_DIR="${DISK_PATH}.swtpm"
    mkdir -p "${TPM_STATE_DIR}"
    TPM_SOCK="${TPM_STATE_DIR}/swtpm-sock"
    rm -f "${TPM_SOCK}"
    swtpm socket --tpm2 \
        --tpmstate "dir=${TPM_STATE_DIR}" \
        --ctrl "type=unixio,path=${TPM_SOCK}" \
        --log level=1 &
    SWTPM_PID=$!
    for _ in $(seq 1 20); do
        [[ -S "${TPM_SOCK}" ]] && break
        sleep 0.1
    done
    EXTRA_QEMU_ARGS+=(
        -chardev "socket,id=chrtpm,path=${TPM_SOCK}"
        -tpmdev "emulator,id=tpm0,chardev=chrtpm"
        -device "tpm-tis,tpmdev=tpm0"
    )
fi

echo "Launching UEFI VM (secure_boot=${ENABLE_VM_SECURE_BOOT}, tpm2=${ENABLE_VM_TPM2})..."
echo "Inside the live ISO, mount this repo with:"
echo "  mkdir -p /mnt/installer && mount -t 9p -o trans=virtio installer /mnt/installer"

qemu-system-x86_64 \
    "${KVM_ARGS[@]}" \
    -m 4096 \
    -smp 4 \
    "${EXTRA_QEMU_ARGS[@]}" \
    -drive "file=${DISK_PATH},if=virtio,format=qcow2" \
    -cdrom "${ISO_PATH}" \
    -boot order=dc \
    -nic user,model=virtio-net-pci \
    -virtfs "local,path=${REPO_DIR},mount_tag=installer,security_model=none,readonly=on" \
    -vga virtio \
    -display default
