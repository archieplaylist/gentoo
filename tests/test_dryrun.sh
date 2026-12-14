#!/usr/bin/env bash
# tests/test_dryrun.sh - End-to-end --dry-run orchestrator and secret redaction test

printf '\n==> Running test_dryrun.sh\n'

tmp_log="$(mktemp)"
tmp_state="$(mktemp)"

dry_output="$(
    MOCK_UEFI=1 \
    MOCK_CPU_CORES=4 \
    MOCK_RAM_GIB=8 \
    MOCK_CPU_VENDOR=amd \
    MOCK_GPU_DRIVER=amdgpu \
    STATE_FILE="${tmp_state}" \
    GENTOO_ROOT_PASS="SuperSecretRoot123!" \
    GENTOO_USER_PASS="SuperSecretUser456!" \
    GENTOO_LUKS_PASS="SuperSecretLuks789!" \
    bash "${REPO_DIR}/gentoo-install.sh" \
        --config "${REPO_DIR}/config/example.conf" \
        --dry-run \
        --yes \
        --log "${tmp_log}" 2>&1
)"
dry_rc=$?

assert_eq "0" "${dry_rc}" "end-to-end --dry-run exits 0"
assert_contains "${dry_output}" "Preflight host checks" "dry-run reaches step 01"
assert_contains "${dry_output}" "Partition, encrypt & mount disk" "dry-run reaches step 02"
assert_contains "${dry_output}" "Download, verify & extract Stage3" "dry-run reaches step 03"
assert_contains "${dry_output}" "Sync Portage tree, profile & @world" "dry-run reaches step 05 (chroot)"
assert_contains "${dry_output}" "Install & configure UEFI bootloader" "dry-run reaches step 08 (bootloader)"
assert_contains "${dry_output}" "media-fonts/noto-cjk" "dry-run installs CJK fonts for desktop"
assert_contains "${dry_output}" "media-fonts/noto-emoji" "dry-run installs emoji fonts for desktop"
assert_contains "${dry_output}" "Installing gpkg (Gentoo Package Manager TUI)" "dry-run includes gpkg installation step"
assert_contains "${dry_output}" "Gentoo Linux Installation Complete!" "dry-run reaches step 11 (finalize)"

gpkg_dry_out="$(bash "${REPO_DIR}/gpkg/install.sh" --dry-run 2>&1)"
gpkg_dry_rc=$?
assert_eq "0" "${gpkg_dry_rc}" "standalone gpkg/install.sh --dry-run exits 0"
assert_contains "${gpkg_dry_out}" "/opt/gpkg/venv" "standalone dry-run creates /opt/gpkg/venv"

gsvc_dry_out="$(bash "${REPO_DIR}/gsvc/install.sh" --dry-run 2>&1)"
gsvc_dry_rc=$?
assert_eq "0" "${gsvc_dry_rc}" "standalone gsvc/install.sh --dry-run exits 0"
assert_contains "${gsvc_dry_out}" "/opt/gsvc/venv" "standalone dry-run creates /opt/gsvc/venv"

log_contents="$(cat "${tmp_log}")"
assert_not_contains "${log_contents}" "SuperSecretRoot123!" "log file does not leak root password"
assert_not_contains "${log_contents}" "SuperSecretUser456!" "log file does not leak user password"
assert_not_contains "${log_contents}" "SuperSecretLuks789!" "log file does not leak LUKS passphrase"

# Layered per-host --dry-run tests (all 4 hosts)
for h in desktop laptop work vm; do
    host_dry_out="$(
        MOCK_UEFI=1 \
        MOCK_CPU_CORES=4 \
        MOCK_RAM_GIB=8 \
        MOCK_CPU_VENDOR=intel \
        MOCK_GPU_DRIVER=intel \
        STATE_FILE="${tmp_state}" \
        GENTOO_ROOT_PASS="Secret1" \
        GENTOO_USER_PASS="Secret2" \
        GENTOO_LUKS_PASS="Secret3" \
        bash "${REPO_DIR}/gentoo-install.sh" \
            --host "${h}" \
            --dry-run \
            --yes \
            --log "${tmp_log}" 2>&1
    )"
    host_rc=$?
    assert_eq "0" "${host_rc}" "--host ${h} --dry-run exits 0"
    assert_contains "${host_dry_out}" "sbctl create-keys" "--host ${h} prepares Secure Boot keys"
    assert_contains "${host_dry_out}" "bootctl install --esp-path=/efi" "--host ${h} installs systemd-boot"
    assert_contains "${host_dry_out}" "gentoo-boot-enroll" "--host ${h} installs gentoo-boot-enroll helper"
    if [[ "${h}" == "desktop" ]]; then
        assert_not_contains "${host_dry_out}" "app-crypt/clevis" "--host desktop skips clevis (unencrypted root)"
    else
        assert_contains "${host_dry_out}" "app-crypt/clevis" "--host ${h} installs clevis for OpenRC TPM2"
    fi
    assert_contains "${host_dry_out}" "Apply system optimizations & services" "--host ${h} reaches step 10b_optimizations"
    assert_contains "${host_dry_out}" "Install app groups, flatpaks & home config" "--host ${h} reaches step 10c_apps_home"
done

# Live --apply --dry-run test (skips disk wipe & stage3, syncs optimizations/apps/dotfiles)
apply_dry_out="$(
    MOCK_CPU_CORES=4 \
    MOCK_RAM_GIB=8 \
    MOCK_CPU_VENDOR=intel \
    MOCK_GPU_DRIVER=intel \
    STATE_FILE="${tmp_state}" \
    bash "${REPO_DIR}/gentoo-install.sh" \
        --host work \
        --apply \
        --dry-run \
        --log "${tmp_log}" 2>&1
)"
apply_rc=$?
assert_eq "0" "${apply_rc}" "--host work --apply --dry-run exits 0"
assert_contains "${apply_dry_out}" "LIVE APPLY DRY-RUN" "--apply summary reports live apply mode"
assert_not_contains "${apply_dry_out}" "Partition, encrypt & mount disk" "--apply skips disk partitioning"
assert_contains "${apply_dry_out}" "Sync system optimizations & services" "--apply runs optimizations sync"
assert_contains "${apply_dry_out}" "Sync app groups, flatpaks & home config" "--apply runs app groups & dotfiles sync"
assert_contains "${apply_dry_out}" "Live apply completed for host 'central8'" "--apply finishes cleanly"

rm -f "${tmp_log}" "${tmp_state}"
