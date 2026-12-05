#!/usr/bin/env bash
# lib/detect.sh - Hardware and environment detection utilities

if [[ -n "${_GENTOO_DETECT_SH:-}" ]]; then
    return 0
fi
readonly _GENTOO_DETECT_SH=1

# Detect CPU thread count
detect_cpu_cores() {
    if [[ -n "${MOCK_CPU_CORES:-}" ]]; then
        printf '%s' "${MOCK_CPU_CORES}"
        return 0
    fi
    if command -v nproc >/dev/null 2>&1; then
        nproc
    elif [[ -r /proc/cpuinfo ]]; then
        grep -c '^processor' /proc/cpuinfo
    else
        printf '4'
    fi
}

# Detect total system RAM in GiB (rounded down, minimum 1)
detect_ram_gib() {
    if [[ -n "${MOCK_RAM_GIB:-}" ]]; then
        printf '%s' "${MOCK_RAM_GIB}"
        return 0
    fi
    if [[ -r /proc/meminfo ]]; then
        local kb
        kb="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
        local gib=$(( kb / 1024 / 1024 ))
        (( gib < 1 )) && gib=1
        printf '%s' "${gib}"
    else
        printf '4'
    fi
}

# Detect CPU vendor: intel | amd | unknown
detect_cpu_vendor() {
    if [[ -n "${MOCK_CPU_VENDOR:-}" ]]; then
        printf '%s' "${MOCK_CPU_VENDOR}"
        return 0
    fi
    if [[ -r /proc/cpuinfo ]]; then
        if grep -qm1 'GenuineIntel' /proc/cpuinfo; then
            printf 'intel'
            return 0
        elif grep -qm1 'AuthenticAMD' /proc/cpuinfo; then
            printf 'amd'
            return 0
        fi
    fi
    printf 'unknown'
}

# Detect GPU vendor via lspci: amdgpu | intel | nvidia | virtio | vmware | none
detect_gpu_driver() {
    if [[ -n "${MOCK_GPU_DRIVER:-}" ]]; then
        printf '%s' "${MOCK_GPU_DRIVER}"
        return 0
    fi
    if ! command -v lspci >/dev/null 2>&1; then
        printf 'none'
        return 0
    fi
    local vga
    vga="$(lspci 2>/dev/null | grep -iE 'VGA|3D|Display' || true)"
    if grep -qi 'NVIDIA' <<< "${vga}"; then
        printf 'nvidia'
    elif grep -qiE 'AMD|ATI|Radeon' <<< "${vga}"; then
        printf 'amdgpu'
    elif grep -qi 'Intel' <<< "${vga}"; then
        printf 'intel'
    elif grep -qiE 'Virtio|QXL|Red Hat' <<< "${vga}"; then
        printf 'virtio'
    elif grep -qi 'VMware' <<< "${vga}"; then
        printf 'vmware'
    else
        printf 'none'
    fi
}

# Check if system booted in UEFI mode
is_uefi_boot() {
    if [[ -n "${MOCK_UEFI:-}" ]]; then
        [[ "${MOCK_UEFI}" == "1" ]]
        return $?
    fi
    [[ -d /sys/firmware/efi/efivars ]] || [[ -d /sys/firmware/efi ]]
}

# List candidate installation disks as "path|size|model" lines
list_block_disks() {
    if [[ -n "${MOCK_DISKS:-}" ]]; then
        printf '%s\n' "${MOCK_DISKS}"
        return 0
    fi
    if command -v lsblk >/dev/null 2>&1; then
        lsblk -dn -o PATH,SIZE,MODEL,TYPE 2>/dev/null | awk '$NF == "disk" {
            path=$1; size=$2; model="";
            for (i=3; i<NF; i++) model = model (model=="" ? "" : " ") $i;
            if (model == "") model = "Disk";
            printf "%s|%s|%s\n", path, size, model;
        }'
    fi
}

# Recommend MAKEOPTS jobs based on cores and RAM (2 GiB per job cap to avoid OOM)
recommend_makeopts_jobs() {
    local cores ram max_by_ram jobs
    cores="$(detect_cpu_cores)"
    ram="$(detect_ram_gib)"
    max_by_ram=$(( ram / 2 ))
    (( max_by_ram < 1 )) && max_by_ram=1
    if (( cores <= max_by_ram )); then
        jobs="${cores}"
    else
        jobs="${max_by_ram}"
    fi
    printf '%s' "${jobs}"
}

# Map GPU_DRIVER selection to Gentoo VIDEO_CARDS make.conf value
gpu_driver_to_video_cards() {
    local driver="$1"
    case "${driver}" in
        amdgpu)  printf 'amdgpu radeonsi' ;;
        intel)   printf 'intel' ;;
        nvidia)  printf 'nvidia' ;;
        nouveau) printf 'nouveau' ;;
        virtio)  printf 'virgl' ;;
        vmware)  printf 'vmware' ;;
        none|"") printf '' ;;
        *)       printf '%s' "${driver}" ;;
    esac
}
