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

log_contents="$(cat "${tmp_log}")"
assert_not_contains "${log_contents}" "SuperSecretRoot123!" "log file does not leak root password"
assert_not_contains "${log_contents}" "SuperSecretUser456!" "log file does not leak user password"
assert_not_contains "${log_contents}" "SuperSecretLuks789!" "log file does not leak LUKS passphrase"

rm -f "${tmp_log}" "${tmp_state}"
