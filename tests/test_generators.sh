#!/usr/bin/env bash
# tests/test_generators.sh - Unit tests for Stage3 URLs, make.conf, fstab, cmdline, and part_path

printf '\n==> Running test_generators.sh\n'

# shellcheck source=lib/common.sh
source "${REPO_DIR}/lib/common.sh"
# shellcheck source=lib/detect.sh
source "${REPO_DIR}/lib/detect.sh"
# shellcheck source=lib/validate.sh
source "${REPO_DIR}/lib/validate.sh"
# shellcheck source=steps/02_disk.sh
source "${REPO_DIR}/steps/02_disk.sh"
# shellcheck source=steps/03_stage3.sh
source "${REPO_DIR}/steps/03_stage3.sh"
# shellcheck source=steps/04_portage_prep.sh
source "${REPO_DIR}/steps/04_portage_prep.sh"
# shellcheck source=steps/07_kernel.sh
source "${REPO_DIR}/steps/07_kernel.sh"
# shellcheck source=steps/08_bootloader.sh
source "${REPO_DIR}/steps/08_bootloader.sh"
# shellcheck source=steps/09_network_audio.sh
source "${REPO_DIR}/steps/09_network_audio.sh"
# shellcheck source=steps/10_desktop.sh
source "${REPO_DIR}/steps/10_desktop.sh"
# shellcheck source=steps/10b_optimizations.sh
source "${REPO_DIR}/steps/10b_optimizations.sh"
# shellcheck source=steps/10c_apps_home.sh
source "${REPO_DIR}/steps/10c_apps_home.sh"

# 1. Partition path naming
assert_eq "/dev/sda1" "$(part_path /dev/sda 1)" "part_path SATA disk"
assert_eq "/dev/nvme0n1p1" "$(part_path /dev/nvme0n1 1)" "part_path NVMe disk"
assert_eq "/dev/mmcblk0p2" "$(part_path /dev/mmcblk0 2)" "part_path MMC disk"

# 2. Stage3 slug resolution across the matrix
assert_eq "openrc" "$(resolve_stage3_slug openrc glibc minimal)" "slug openrc/glibc/minimal"
assert_eq "systemd" "$(resolve_stage3_slug systemd glibc minimal)" "slug systemd/glibc/minimal"
assert_eq "desktop-systemd" "$(resolve_stage3_slug systemd glibc desktop)" "slug systemd/glibc/desktop"
assert_eq "desktop-openrc" "$(resolve_stage3_slug openrc glibc desktop)" "slug openrc/glibc/desktop"
assert_eq "hardened-openrc" "$(resolve_stage3_slug openrc glibc hardened)" "slug openrc/glibc/hardened"
assert_eq "hardened-nomultilib-openrc" "$(resolve_stage3_slug openrc glibc hardened-nomultilib)" "slug openrc/glibc/hardened-nomultilib"
assert_eq "musl" "$(resolve_stage3_slug openrc musl minimal)" "slug openrc/musl/minimal"
assert_eq "musl-hardened" "$(resolve_stage3_slug openrc musl hardened)" "slug openrc/musl/hardened"

# 3. Parse latest-stage3-*.txt
sample_txt="$(cat <<'EOF'
# Comment header
20261201T164802Z/stage3-amd64-desktop-systemd-20261201T164802Z.tar.xz 412345678
EOF
)"
assert_eq "20261201T164802Z/stage3-amd64-desktop-systemd-20261201T164802Z.tar.xz" \
    "$(parse_stage3_relpath "${sample_txt}")" \
    "parse_stage3_relpath extracts tarball path"

# 3b. Parse Gentoo .DIGESTS (SHA512 + BLAKE2B, PGP-signed, with CONTENTS.gz and optional leading *)
sample_digests="$(mktemp)"
cat <<'EOF' > "${sample_digests}"
-----BEGIN PGP SIGNED MESSAGE-----
Hash: SHA512

# SHA512 HASH
aaaa1111  stage3-amd64-desktop-openrc-20261206T170153Z.tar.xz
bbbb2222  stage3-amd64-desktop-openrc-20261206T170153Z.tar.xz.CONTENTS.gz
# BLAKE2B HASH
cccc3333 *stage3-amd64-desktop-openrc-20261206T170153Z.tar.xz
dddd4444  stage3-amd64-desktop-openrc-20261206T170153Z.tar.xz.CONTENTS.gz
-----BEGIN PGP SIGNATURE-----
iQIzBAEBCgAdFiEE
-----END PGP SIGNATURE-----
EOF
assert_eq "aaaa1111" \
    "$(parse_stage3_digest "${sample_digests}" "SHA512" "stage3-amd64-desktop-openrc-20261206T170153Z.tar.xz")" \
    "parse_stage3_digest extracts SHA512 hash"
assert_eq "cccc3333" \
    "$(parse_stage3_digest "${sample_digests}" "BLAKE2B" "stage3-amd64-desktop-openrc-20261206T170153Z.tar.xz")" \
    "parse_stage3_digest extracts BLAKE2B hash with leading *"
assert_eq "" \
    "$(parse_stage3_digest "${sample_digests}" "SHA256" "stage3-amd64-desktop-openrc-20261206T170153Z.tar.xz")" \
    "parse_stage3_digest returns empty when SHA256 section absent"
rm -f "${sample_digests}"

# 4. make.conf generator
load_config_file "${REPO_DIR}/config/example.conf"
MOCK_CPU_CORES=8
MOCK_RAM_GIB=16
MOCK_GPU_DRIVER="amdgpu"
mc_out="$(generate_make_conf)"
assert_contains "${mc_out}" 'MAKEOPTS="-j8"' "make.conf MAKEOPTS uses cores/RAM recommendation"
assert_contains "${mc_out}" 'VIDEO_CARDS="amdgpu radeonsi"' "make.conf VIDEO_CARDS mapped"
assert_contains "${mc_out}" 'FEATURES="getbinpkg binpkg-request-signature"' "make.conf enables binhost"
assert_contains "${mc_out}" 'GRUB_PLATFORMS="efi-64"' "make.conf enables GRUB efi-64"

# 5. fstab generator (Btrfs + zram)
FILESYSTEM="btrfs"
SWAP_TYPE="zram"
fstab_btrfs="$(generate_fstab "EFI-111" "ROOT-222" "")"
assert_contains "${fstab_btrfs}" "UUID=EFI-111" "btrfs fstab contains EFI UUID"
assert_contains "${fstab_btrfs}" "subvol=@home" "btrfs fstab contains @home subvolume"
assert_contains "${fstab_btrfs}" "subvol=@snapshots" "btrfs fstab contains @snapshots subvolume"

# 6. fstab generator (ext4 + swap partition)
FILESYSTEM="ext4"
SWAP_TYPE="partition"
fstab_ext4="$(generate_fstab "EFI-111" "ROOT-222" "SWAP-333")"
assert_contains "${fstab_ext4}" "ext4" "ext4 fstab contains ext4 root"
assert_contains "${fstab_ext4}" "UUID=SWAP-333" "ext4 fstab contains swap UUID"

# 6b. fstab generator (XFS + zram)
FILESYSTEM="xfs"
SWAP_TYPE="zram"
fstab_xfs="$(generate_fstab "EFI-111" "ROOT-222" "")"
assert_contains "${fstab_xfs}" "xfs" "xfs fstab contains xfs root"
assert_contains "${fstab_xfs}" "noatime" "xfs fstab contains noatime"
assert_contains "${fstab_xfs}" "0 0" "xfs fstab uses 0 0 dump/pass"

# 7. Kernel cmdline generator (LUKS2 + Btrfs vs Plain ext4 vs XFS)
ENCRYPT_ROOT="yes"
FILESYSTEM="btrfs"
cmd_luks="$(generate_kernel_cmdline "ROOT-222" "LUKS-999")"
assert_eq "rd.luks.uuid=LUKS-999 root=UUID=ROOT-222 rootflags=subvol=@ rw quiet" "${cmd_luks}" "cmdline LUKS2 + Btrfs"

ENCRYPT_ROOT="no"
FILESYSTEM="ext4"
cmd_plain="$(generate_kernel_cmdline "ROOT-222" "")"
assert_eq "root=UUID=ROOT-222 rw quiet" "${cmd_plain}" "cmdline plain ext4"

ENCRYPT_ROOT="no"
FILESYSTEM="xfs"
cmd_xfs="$(generate_kernel_cmdline "ROOT-222" "")"
assert_eq "root=UUID=ROOT-222 rw quiet" "${cmd_xfs}" "cmdline plain xfs"

ENCRYPT_ROOT="yes"
FILESYSTEM="xfs"
cmd_xfs_luks="$(generate_kernel_cmdline "ROOT-222" "LUKS-999")"
assert_eq "rd.luks.uuid=LUKS-999 root=UUID=ROOT-222 rw quiet" "${cmd_xfs_luks}" "cmdline LUKS2 + xfs"

grub_luks="$(generate_grub_default "${cmd_xfs_luks}")"
assert_contains "${grub_luks}" "GRUB_ENABLE_CRYPTODISK=y" "grub default enables cryptodisk for LUKS2 root"
ENCRYPT_ROOT="no"
grub_plain="$(generate_grub_default "root=UUID=ROOT-222 rw quiet")"
assert_not_contains "${grub_plain}" "GRUB_ENABLE_CRYPTODISK" "grub default omits cryptodisk when unencrypted"

# 8. make.conf includes cups + zeroconf when ENABLE_PRINTING=yes
load_config_file "${REPO_DIR}/config/example.conf"
ENABLE_PRINTING="yes"
mc_print="$(generate_make_conf)"
assert_contains "${mc_print}" "cups zeroconf" "make.conf enables cups and zeroconf USE flags"

# 9. Gaming package.use generator (NVIDIA + PipeWire vs AMD + none)
AUDIO_STACK="pipewire"
gpu_use_nv="$(generate_gaming_package_use "nvidia")"
assert_contains "${gpu_use_nv}" "x11-drivers/nvidia-drivers abi_x86_32" "gaming package.use includes nvidia 32-bit"
assert_contains "${gpu_use_nv}" "media-video/pipewire abi_x86_32" "gaming package.use includes pipewire 32-bit"
assert_contains "${gpu_use_nv}" "media-libs/vulkan-loader abi_x86_32" "gaming package.use includes vulkan-loader 32-bit"

AUDIO_STACK="none"
gpu_use_amd="$(generate_gaming_package_use "amdgpu")"
assert_not_contains "${gpu_use_amd}" "nvidia-drivers" "gaming package.use omits nvidia for amdgpu"
assert_not_contains "${gpu_use_amd}" "pipewire" "gaming package.use omits pipewire when AUDIO_STACK=none"

# 10. Display manager auto-resolution for supported DEs
assert_eq "none"    "$(resolve_display_manager none auto)"   "auto DM for none"
assert_eq "sddm"    "$(resolve_display_manager plasma auto)" "auto DM for plasma"
assert_eq "gdm"     "$(resolve_display_manager gnome auto)"  "auto DM for gnome"
assert_eq "lightdm" "$(resolve_display_manager xfce auto)"   "auto DM for xfce"

# 11. Rootless Docker generators
docker_prof="$(generate_docker_rootless_profile)"
assert_contains "${docker_prof}" 'export DOCKER_HOST="unix://${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/docker.sock"' "docker-rootless profile exports DOCKER_HOST"

docker_openrc="$(generate_docker_rootless_openrc_service "mario")"
assert_contains "${docker_openrc}" 'supervisor="supervise-daemon"' "OpenRC docker-rootless uses supervise-daemon"
assert_contains "${docker_openrc}" 'command_user="mario"' "OpenRC docker-rootless runs as target user"
assert_contains "${docker_openrc}" 'command="/usr/bin/dockerd-rootless.sh"' "OpenRC docker-rootless runs dockerd-rootless.sh"

docker_systemd="$(generate_docker_rootless_systemd_unit)"
assert_contains "${docker_systemd}" "ExecStart=/usr/bin/dockerd-rootless.sh" "systemd docker-rootless unit starts dockerd-rootless.sh"
assert_contains "${docker_systemd}" "WantedBy=default.target" "systemd docker-rootless unit wanted by default.target"

# 12. NixOS-adapted system optimization generators
load_host_config "desktop" "${REPO_DIR}"
sysctl_gaming="$(generate_sysctl_conf)"
assert_contains "${sysctl_gaming}" "vm.swappiness = 180" "sysctl sets swappiness=180 for zram"
assert_contains "${sysctl_gaming}" "vm.vfs_cache_pressure = 50" "sysctl keeps vfs_cache_pressure=50"
assert_contains "${sysctl_gaming}" "vm.max_map_count = 1048576" "sysctl sets vm.max_map_count for gaming"

cmd_gaming="$(generate_kernel_cmdline "ROOT-222" "")"
assert_contains "${cmd_gaming}" "split_lock_detect=off" "gaming kernel cmdline includes split_lock_detect=off"

load_host_config "desktop" "${REPO_DIR}"
nft_desktop="$(generate_nftables_conf)"
assert_contains "${nft_desktop}" "47984" "nftables opens Sunshine ports when enabled on desktop"

load_host_config "work" "${REPO_DIR}"
nft_work="$(generate_nftables_conf)"
assert_contains "${nft_work}" "policy drop;" "nftables defaults to drop input"
assert_contains "${nft_work}" "53317" "nftables opens LocalSend 53317 on desktop hosts"
assert_not_contains "${nft_work}" "47984" "work nftables omits Sunshine ports"
assert_contains "${nft_work}" "80, 2575" "nftables opens work TCP ports 80 and 2575"

fstab_work="$(generate_fstab "EFI-111" "ROOT-222" "")"
assert_contains "${fstab_work}" "/mnt/datafile" "work fstab includes EXTRA_FSTAB_ENTRIES /mnt/datafile"

load_host_config "vm" "${REPO_DIR}"
assert_eq "25" "$(resolve_zram_percent)" "VM resolves zram to 25% of RAM"
load_host_config "work" "${REPO_DIR}"
assert_eq "100" "$(resolve_zram_percent)" "bare-metal host resolves zram to 100% of RAM"

gm_ini="$(generate_gamemode_ini)"
assert_contains "${gm_ini}" "renice=-5" "gamemode.ini sets renice=-5"
assert_contains "${gm_ini}" "powerprofilesctl set performance" "gamemode.ini hooks powerprofilesctl"

pw_ll="$(generate_pipewire_lowlatency_conf)"
assert_contains "${pw_ll}" "default.clock.quantum = 128" "pipewire low-latency sets 128 quantum"

lid_conf="$(generate_laptop_logind_conf)"
assert_contains "${lid_conf}" "HandleLidSwitchExternalPower=ignore" "laptop logind ignores lid on AC power"

# 13. App group package & flatpak resolver
load_host_config "work" "${REPO_DIR}"
resolve_app_group_packages
assert_contains "${RESOLVED_PORTAGE_PKGS[*]}" "www-client/firefox-bin" "work resolves firefox-bin"
assert_contains "${RESOLVED_PORTAGE_PKGS[*]}" "dev-db/dbeaver-bin" "work resolves dbeaver-bin"
assert_contains "${RESOLVED_GURU_PKGS[*]}" "dev-vcs/lazygit" "work resolves lazygit from GURU"
assert_contains "${RESOLVED_FLATPAK_APPS[*]}" "rest.insomnia.Insomnia" "work resolves Insomnia flatpak"
assert_contains "${RESOLVED_FLATPAK_APPS[*]}" "org.onlyoffice.desktopeditors" "work resolves OnlyOffice flatpak"

bashrc_work="$(generate_user_bashrc_snippet)"
assert_contains "${bashrc_work}" "websvr-restart" "work bashrc snippet includes websvr-restart alias"
assert_contains "${bashrc_work}" "PI_TELEMETRY" "AI-enabled host exports PI_TELEMETRY=0"

# 14. Secure Boot, UKI & TPM2 generators
assert_eq "0+7" "$(normalize_tpm2_pcrs_systemd "0,7")" "normalize_tpm2_pcrs_systemd converts comma to plus"
assert_eq "0,7" "$(normalize_tpm2_pcrs_clevis "0+7")" "normalize_tpm2_pcrs_clevis converts plus to comma"

load_host_config "work" "${REPO_DIR}"
mc_sb="$(generate_make_conf)"
assert_contains "${mc_sb}" 'SECUREBOOT_SIGN_KEY="/var/lib/sbctl/keys/db/db.key"' "make.conf emits SECUREBOOT_SIGN_KEY"
assert_contains "${mc_sb}" 'SECUREBOOT_SIGN_CERT="/var/lib/sbctl/keys/db/db.pem"' "make.conf emits SECUREBOOT_SIGN_CERT"
assert_not_contains "${mc_sb}" 'GRUB_PLATFORMS' "make.conf omits GRUB_PLATFORMS for systemd-boot"

ik_openrc="$(generate_installkernel_use)"
assert_contains "${ik_openrc}" "sys-kernel/installkernel dracut systemd-boot uki" "installkernel USE enables uki + systemd-boot"
assert_contains "${ik_openrc}" "sys-apps/systemd-utils boot ukify" "OpenRC enables systemd-utils boot + ukify"

dracut_openrc="$(generate_dracut_conf)"
assert_contains "${dracut_openrc}" "clevis" "OpenRC TPM2 dracut config includes clevis module"
assert_contains "${dracut_openrc}" 'uefi="yes"' "UKI dracut config enables uefi=yes"
assert_contains "${dracut_openrc}" 'uefi_secureboot_key="/var/lib/sbctl/keys/db/db.key"' "Secure Boot dracut config sets sbctl key"

INIT_SYSTEM="systemd"
ik_systemd="$(generate_installkernel_use)"
assert_contains "${ik_systemd}" "sys-apps/systemd boot cryptsetup tpm" "systemd enables boot + cryptsetup + tpm USE flags"
dracut_systemd="$(generate_dracut_conf)"
assert_contains "${dracut_systemd}" "tpm2-tss" "systemd TPM2 dracut config includes tpm2-tss module"

crypttab_out="$(generate_crypttab "LUKS-999")"
assert_contains "${crypttab_out}" "cryptroot UUID=LUKS-999 none tpm2-device=auto" "crypttab binds LUKS UUID with tpm2-device=auto"

sb_hook_out="$(generate_sbctl_postinst_hook)"
assert_contains "${sb_hook_out}" "sbctl sign -s" "sbctl postinst hook signs UKIs"

enroll_conf_out="$(generate_boot_enroll_conf "LUKS-999")"
assert_contains "${enroll_conf_out}" 'TPM2_PCRS="7"' "boot-enroll conf includes TPM2_PCRS"
assert_contains "${enroll_conf_out}" 'LUKS_PART_UUID="LUKS-999"' "boot-enroll conf includes LUKS_PART_UUID"
