#!/usr/bin/env bash
# steps/03_stage3.sh - Auto-discover, download, verify, and extract Gentoo amd64 Stage3 tarball

stage3_latest_txt_url() {
    local mirror="${1%/}"
    local slug="$2"
    printf '%s/releases/amd64/autobuilds/latest-stage3-amd64-%s.txt' "${mirror}" "${slug}"
}

# Parse the relative tarball path from latest-stage3-*.txt content
parse_stage3_relpath() {
    local txt_content="$1"
    awk '!/^#/ && NF >= 1 && $1 ~ /\.tar\.xz$/ { print $1; exit }' <<< "${txt_content}"
}

_fetch_to_stdout() {
    local url="$1"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "${url}"
    else
        wget -qO- "${url}"
    fi
}

_download_file() {
    local url="$1"
    local dest="$2"
    if command -v curl >/dev/null 2>&1; then
        run_cmd curl -fL --progress-bar -o "${dest}" "${url}"
    else
        run_cmd wget -O "${dest}" "${url}"
    fi
}

step_03_stage3() {
    local slug latest_url
    slug="$(resolve_stage3_slug "${INIT_SYSTEM}" "${LIBC}" "${STAGE3_VARIANT}")"
    latest_url="$(stage3_latest_txt_url "${MIRROR_URL}" "${slug}")"

    log_info "Resolving latest Stage3 tarball for slug 'amd64-${slug}'..."
    log_info "Metadata URL: ${latest_url}"

    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log_info "[DRY-RUN] Would fetch ${latest_url}, verify SHA256/GPG digests, and extract Stage3 into ${MOUNTPOINT}."
        return 0
    fi

    local latest_txt relpath tarball_url digests_url tarball_name stage3_dir
    latest_txt="$(_fetch_to_stdout "${latest_url}")" || die "Failed to fetch Stage3 metadata from ${latest_url}"
    relpath="$(parse_stage3_relpath "${latest_txt}")"
    if [[ -z "${relpath}" ]]; then
        die "Could not parse Stage3 tarball path from ${latest_url}"
    fi

    tarball_url="${MIRROR_URL%/}/releases/amd64/autobuilds/${relpath}"
    digests_url="${tarball_url}.DIGESTS"
    tarball_name="$(basename "${relpath}")"
    stage3_dir="${MOUNTPOINT}/tmp"
    run_cmd mkdir -p "${stage3_dir}"

    log_info "Downloading ${tarball_name}..."
    _download_file "${tarball_url}" "${stage3_dir}/${tarball_name}"
    _download_file "${digests_url}" "${stage3_dir}/${tarball_name}.DIGESTS"

    # Verify SHA256 checksum
    log_info "Verifying SHA256 checksum for ${tarball_name}..."
    local expected_sha actual_sha
    expected_sha="$(awk -v f="${tarball_name}" '
        /^# SHA256 HASH/ { in_sha=1; next }
        /^#/ { in_sha=0; next }
        in_sha && $2 == f { print $1; exit }
    ' "${stage3_dir}/${tarball_name}.DIGESTS")"

    if [[ -z "${expected_sha}" ]]; then
        die "Could not find SHA256 entry for ${tarball_name} in .DIGESTS file."
    fi

    actual_sha="$(sha256sum "${stage3_dir}/${tarball_name}" | awk '{print $1}')"
    if [[ "${expected_sha}" != "${actual_sha}" ]]; then
        die "SHA256 mismatch for ${tarball_name}! Expected: ${expected_sha}, Got: ${actual_sha}"
    fi
    log_ok "SHA256 checksum verified."

    # Optional GPG verification when Gentoo release keyring is present
    if command -v gpg >/dev/null 2>&1; then
        local keyring="/usr/share/openpgp-keys/gentoo-release.asc"
        if [[ -f "${keyring}" ]]; then
            log_info "Verifying GPG signature on .DIGESTS using ${keyring}..."
            gpg --import "${keyring}" >/dev/null 2>&1 || true
            if gpg --verify "${stage3_dir}/${tarball_name}.DIGESTS" >/dev/null 2>&1; then
                log_ok "GPG signature verified."
            else
                log_warn "GPG signature verification failed or key untrusted; SHA256 digest passed."
            fi
        else
            log_warn "Gentoo OpenPGP keyring not found at ${keyring}; skipping GPG verification (SHA256 verified)."
        fi
    fi

    log_info "Extracting ${tarball_name} into ${MOUNTPOINT}..."
    run_cmd tar xpvf "${stage3_dir}/${tarball_name}" --xattrs-include='*.*' --numeric-owner -C "${MOUNTPOINT}"
    run_cmd rm -f "${stage3_dir}/${tarball_name}" "${stage3_dir}/${tarball_name}.DIGESTS"
    log_ok "Stage3 extracted successfully."
}
