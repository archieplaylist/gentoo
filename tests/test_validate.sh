#!/usr/bin/env bash
# tests/test_validate.sh - Unit tests for config parsing and Gentoo compatibility matrix

printf '\n==> Running test_validate.sh\n'

# shellcheck source=lib/common.sh
source "${REPO_DIR}/lib/common.sh"
# shellcheck source=lib/detect.sh
source "${REPO_DIR}/lib/detect.sh"
# shellcheck source=lib/validate.sh
source "${REPO_DIR}/lib/validate.sh"

LOG_FILE=""
MOCK_GPU_DRIVER="amdgpu"

# 1. Example config loads and validates cleanly
assert_ok "load config/example.conf" load_config_file "${REPO_DIR}/config/example.conf"
assert_ok "validate config/example.conf" validate_config
assert_eq "0" "${#VALIDATION_ERRORS[@]}" "example.conf has 0 validation errors"

# 2. musl + systemd must be rejected
load_config_file "${REPO_DIR}/config/example.conf"
LIBC="musl"
INIT_SYSTEM="systemd"
STAGE3_VARIANT="minimal"
DESKTOP_ENV="none"
BOOTLOADER="grub"
assert_fail "reject musl + systemd" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "LIBC=musl requires INIT_SYSTEM=openrc" "musl+systemd error message"

# 3. musl + openrc + minimal is valid, with binhost warning
load_config_file "${REPO_DIR}/config/example.conf"
LIBC="musl"
INIT_SYSTEM="openrc"
STAGE3_VARIANT="minimal"
DESKTOP_ENV="none"
BOOTLOADER="grub"
USE_BINHOST="yes"
KERNEL_TYPE="gentoo-kernel"
assert_ok "accept musl + openrc + minimal" validate_config
assert_contains "${VALIDATION_WARNINGS[*]}" "Official Gentoo binhost is not available" "musl binhost warning"

# 4. GNOME + OpenRC must be rejected
load_config_file "${REPO_DIR}/config/example.conf"
INIT_SYSTEM="openrc"
DESKTOP_ENV="gnome"
BOOTLOADER="grub"
assert_fail "reject gnome + openrc" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "DESKTOP_ENV=gnome requires INIT_SYSTEM=systemd" "gnome+openrc error message"

# 5. systemd-boot + OpenRC/glibc is accepted; systemd-boot + musl is rejected
load_config_file "${REPO_DIR}/config/example.conf"
LIBC="glibc"
INIT_SYSTEM="openrc"
DESKTOP_ENV="xfce"
BOOTLOADER="systemd-boot"
assert_ok "accept systemd-boot + openrc + glibc" validate_config

load_config_file "${REPO_DIR}/config/example.conf"
LIBC="musl"
INIT_SYSTEM="openrc"
STAGE3_VARIANT="minimal"
DESKTOP_ENV="none"
BOOTLOADER="systemd-boot"
assert_fail "reject systemd-boot + musl" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "BOOTLOADER=systemd-boot requires LIBC=glibc" "systemd-boot+musl error"

# 6. nvidia + musl must be rejected
load_config_file "${REPO_DIR}/config/example.conf"
LIBC="musl"
INIT_SYSTEM="openrc"
STAGE3_VARIANT="minimal"
DESKTOP_ENV="xfce"
BOOTLOADER="grub"
GPU_DRIVER="nvidia"
assert_fail "reject nvidia + musl" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "GPU_DRIVER=nvidia (proprietary) is not supported on LIBC=musl" "nvidia+musl error"

# 7. hardened + systemd must be rejected
load_config_file "${REPO_DIR}/config/example.conf"
LIBC="glibc"
INIT_SYSTEM="systemd"
STAGE3_VARIANT="hardened"
DESKTOP_ENV="none"
assert_fail "reject hardened + systemd" validate_config

# 8. Unknown config key rejected by safe parser
tmp_bad_conf="$(mktemp)"
printf 'TARGET_DISK="/dev/sda"\nEVIL_KEY="$(whoami)"\n' > "${tmp_bad_conf}"
assert_fail "reject unknown config key" load_config_file "${tmp_bad_conf}"
rm -f "${tmp_bad_conf}"

# 9. XFS filesystem is accepted, unsupported filesystem is rejected
load_config_file "${REPO_DIR}/config/example.conf"
FILESYSTEM="xfs"
assert_ok "accept FILESYSTEM=xfs" validate_config
assert_eq "0" "${#VALIDATION_ERRORS[@]}" "xfs config has 0 validation errors"

FILESYSTEM="zfs"
assert_fail "reject unsupported FILESYSTEM=zfs" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "Expected: ext4 | btrfs | xfs." "invalid filesystem error lists xfs"

# 10. Printing & gaming validation and compatibility guardrails
load_config_file "${REPO_DIR}/config/example.conf"
ENABLE_PRINTING="yes"
ENABLE_GAMING="yes"
assert_ok "accept printing + gaming on glibc multilib" validate_config
assert_eq "0" "${#VALIDATION_ERRORS[@]}" "printing+gaming on glibc has 0 errors"

load_config_file "${REPO_DIR}/config/example.conf"
LIBC="musl"
INIT_SYSTEM="openrc"
STAGE3_VARIANT="minimal"
DESKTOP_ENV="none"
BOOTLOADER="grub"
ENABLE_GAMING="yes"
assert_fail "reject gaming + musl" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "ENABLE_GAMING=yes requires glibc with 32-bit multilib" "gaming+musl error"

load_config_file "${REPO_DIR}/config/example.conf"
LIBC="glibc"
INIT_SYSTEM="openrc"
STAGE3_VARIANT="hardened-nomultilib"
DESKTOP_ENV="none"
BOOTLOADER="grub"
ENABLE_GAMING="yes"
assert_fail "reject gaming + hardened-nomultilib" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "ENABLE_GAMING=yes requires glibc with 32-bit multilib" "gaming+nomultilib error"

# 11. ENABLE_PKG_TUI validation
load_config_file "${REPO_DIR}/config/example.conf"
assert_eq "yes" "${ENABLE_PKG_TUI}" "example.conf defaults ENABLE_PKG_TUI=yes"
ENABLE_PKG_TUI="no"
assert_ok "accept ENABLE_PKG_TUI=no" validate_config
ENABLE_PKG_TUI="maybe"
assert_fail "reject invalid ENABLE_PKG_TUI=maybe" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "Invalid ENABLE_PKG_TUI" "invalid ENABLE_PKG_TUI error"

# 12. Desktop Environment & Display Manager allowlist (none | plasma | gnome | xfce)
for allowed_de in none plasma gnome xfce; do
    load_config_file "${REPO_DIR}/config/example.conf"
    DESKTOP_ENV="${allowed_de}"
    assert_ok "accept DESKTOP_ENV=${allowed_de}" validate_config
done

for excluded_de in kde hyprland sway; do
    load_config_file "${REPO_DIR}/config/example.conf"
    DESKTOP_ENV="${excluded_de}"
    assert_fail "reject excluded DESKTOP_ENV=${excluded_de}" validate_config
    assert_contains "${VALIDATION_ERRORS[*]}" "Expected: none | plasma | gnome | xfce." "excluded DESKTOP_ENV=${excluded_de} error"
done

load_config_file "${REPO_DIR}/config/example.conf"
DISPLAY_MANAGER="greetd"
assert_fail "reject removed DISPLAY_MANAGER=greetd" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "Expected: auto | sddm | gdm | lightdm | none." "removed greetd error"

# 13. ENABLE_DOCKER_ROOTLESS validation
load_config_file "${REPO_DIR}/config/example.conf"
assert_eq "no" "${ENABLE_DOCKER_ROOTLESS}" "example.conf defaults ENABLE_DOCKER_ROOTLESS=no"
ENABLE_DOCKER_ROOTLESS="yes"
assert_ok "accept ENABLE_DOCKER_ROOTLESS=yes" validate_config
ENABLE_DOCKER_ROOTLESS="invalid"
assert_fail "reject invalid ENABLE_DOCKER_ROOTLESS=invalid" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "Invalid ENABLE_DOCKER_ROOTLESS" "invalid ENABLE_DOCKER_ROOTLESS error"

# 14. ENABLE_FLATPAK validation
load_config_file "${REPO_DIR}/config/example.conf"
assert_eq "no" "${ENABLE_FLATPAK}" "example.conf defaults ENABLE_FLATPAK=no"
ENABLE_FLATPAK="yes"
assert_ok "accept ENABLE_FLATPAK=yes" validate_config
ENABLE_FLATPAK="invalid"
assert_fail "reject invalid ENABLE_FLATPAK=invalid" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "Invalid ENABLE_FLATPAK" "invalid ENABLE_FLATPAK error"

# 15. Layered per-host configs (common.conf + config/hosts/*.conf)
for h in desktop laptop work vm; do
    assert_ok "load_host_config ${h}" load_host_config "${h}" "${REPO_DIR}"
    assert_ok "validate host ${h}" validate_config
    assert_eq "0" "${#VALIDATION_ERRORS[@]}" "host ${h} has 0 validation errors"
    assert_eq "openrc" "${INIT_SYSTEM}" "host ${h} defaults to OpenRC"
    assert_eq "mario" "${USERNAME}" "host ${h} inherits USERNAME=mario from common.conf"
done

load_host_config "work" "${REPO_DIR}"
assert_eq "central8" "${HOSTNAME}" "work host sets HOSTNAME=central8"
assert_eq "plasma" "${DESKTOP_ENV}" "work host uses plasma"
assert_eq "yes" "${ENABLE_DOCKER_ROOTLESS}" "work host enables rootless docker"
assert_eq "yes" "${ENABLE_FLATPAK}" "work host enables flatpak"
assert_eq "80 2575" "${FIREWALL_TCP_PORTS}" "work host opens TCP 80 and 2575"
assert_contains "${FLATPAK_APPS}" "org.localsend.localsend_app" "work host inherits base flatpaks from common.conf"
assert_contains "${FLATPAK_APPS}" "rest.insomnia.Insomnia" "work host appends Insomnia via +="
assert_contains "${EXTRA_FSTAB_ENTRIES}" "/mnt/datafile" "work host defines /mnt/datafile extra mount"

load_host_config "vm" "${REPO_DIR}"
assert_eq "gvms" "${HOSTNAME}" "vm host sets HOSTNAME=gvms"
assert_eq "yes" "${IS_VM}" "vm host sets IS_VM=yes"
assert_eq "no" "${ENABLE_PRINTING}" "vm host overrides ENABLE_PRINTING=no"

# Invalid firewall port & ZRAM_PERCENT rejected
load_host_config "work" "${REPO_DIR}"
FIREWALL_TCP_PORTS="notaport"
assert_fail "reject invalid FIREWALL_TCP_PORTS" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "Invalid port token" "invalid firewall port error"

load_host_config "work" "${REPO_DIR}"
ZRAM_PERCENT="500"
assert_fail "reject ZRAM_PERCENT > 200" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "Invalid ZRAM_PERCENT" "invalid ZRAM_PERCENT error"

# 16. UKI, Secure Boot & TPM2 validation rules
load_config_file "${REPO_DIR}/config/example.conf"
BOOTLOADER="grub"
ENABLE_UKI="yes"
assert_fail "reject ENABLE_UKI=yes with BOOTLOADER=grub" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "ENABLE_UKI=yes requires BOOTLOADER=systemd-boot" "UKI requires systemd-boot error"

load_config_file "${REPO_DIR}/config/example.conf"
BOOTLOADER="systemd-boot"
ENABLE_UKI="no"
ENABLE_SECURE_BOOT="yes"
assert_fail "reject ENABLE_SECURE_BOOT=yes without ENABLE_UKI=yes" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "ENABLE_SECURE_BOOT=yes requires ENABLE_UKI=yes" "SB requires UKI error"

load_config_file "${REPO_DIR}/config/example.conf"
BOOTLOADER="systemd-boot"
ENABLE_UKI="yes"
ENABLE_SECURE_BOOT="yes"
ENABLE_TPM2_UNLOCK="yes"
TPM2_PCRS="0+7"
assert_ok "accept valid UKI + Secure Boot + TPM2 (0+7)" validate_config
assert_eq "0" "${#VALIDATION_ERRORS[@]}" "UKI+SB+TPM2 has 0 errors"

TPM2_PCRS="99"
assert_fail "reject out-of-range TPM2_PCRS=99" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "Invalid PCR index" "out-of-range PCR error"

TPM2_PCRS="abc"
assert_fail "reject non-numeric TPM2_PCRS=abc" validate_config
assert_contains "${VALIDATION_ERRORS[*]}" "Invalid TPM2_PCRS" "non-numeric PCR error"

load_config_file "${REPO_DIR}/config/example.conf"
ENCRYPT_ROOT="no"
ENABLE_TPM2_UNLOCK="yes"
assert_ok "accept ENABLE_TPM2_UNLOCK=yes with ENCRYPT_ROOT=no (with warning)" validate_config
assert_contains "${VALIDATION_WARNINGS[*]}" "ENABLE_TPM2_UNLOCK=yes has no effect when ENCRYPT_ROOT=no" "TPM2 without encryption warning"

# Host defaults for UKI / Secure Boot / TPM2
load_host_config "work" "${REPO_DIR}"
assert_eq "systemd-boot" "${BOOTLOADER}" "work host uses systemd-boot"
assert_eq "yes" "${ENABLE_UKI}" "work host enables UKI"
assert_eq "yes" "${ENABLE_SECURE_BOOT}" "work host enables Secure Boot"
assert_eq "yes" "${ENABLE_TPM2_UNLOCK}" "work host enables TPM2 unlock"
assert_eq "7" "${TPM2_PCRS}" "work host defaults TPM2_PCRS=7"

load_host_config "desktop" "${REPO_DIR}"
assert_eq "systemd-boot" "${BOOTLOADER}" "desktop host uses systemd-boot"
assert_eq "yes" "${ENABLE_UKI}" "desktop host enables UKI"
assert_eq "yes" "${ENABLE_SECURE_BOOT}" "desktop host enables Secure Boot"
assert_eq "no" "${ENABLE_TPM2_UNLOCK}" "desktop host disables TPM2 (unencrypted root)"
