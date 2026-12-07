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

# Extract the expected digest for <tarball_name> under `# <algo> HASH` in a Gentoo .DIGESTS file
parse_stage3_digest() {
    local digests_file="$1"
    local algo="$2"
    local tarball_name="$3"
    awk -v algo="${algo}" -v f="${tarball_name}" '
        { sub(/\r$/, "") }
        $0 ~ ("^# " algo " HASH") { in_section=1; next }
        /^#/ || /^-----/ { in_section=0; next }
        in_section && NF >= 2 {
            name = $2
            sub(/^\*/, "", name)
            if (name == f) {
                print $1
                exit
            }
        }
    ' "${digests_file}"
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
        log_info "[DRY-RUN] Would fetch ${latest_url}, verify SHA512/SHA256/GPG digests, and extract Stage3 into ${MOUNTPOINT}."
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

    # Verify checksum (Gentoo .DIGESTS uses SHA512 and BLAKE2B; fall back to SHA256 if present)
    local digests_file="${stage3_dir}/${tarball_name}.DIGESTS"
    local tarball_path="${stage3_dir}/${tarball_name}"
    local expected_hash="" actual_hash="" verified_algo=""

    if expected_hash="$(parse_stage3_digest "${digests_file}" "SHA512" "${tarball_name}")" && [[ -n "${expected_hash}" ]]; then
        verified_algo="SHA512"
        log_info "Verifying SHA512 checksum for ${tarball_name}..."
        if command -v sha512sum >/dev/null 2>&1; then
            actual_hash="$(sha512sum "${tarball_path}" | awk '{print $1}')"
        elif command -v openssl >/dev/null 2>&1; then
            actual_hash="$(openssl dgst -r -sha512 "${tarball_path}" | awk '{print $1}')"
        else
            die "Neither sha512sum nor openssl found to verify SHA512 checksum."
        fi
    elif expected_hash="$(parse_stage3_digest "${digests_file}" "SHA256" "${tarball_name}")" && [[ -n "${expected_hash}" ]]; then
        verified_algo="SHA256"
        log_info "Verifying SHA256 checksum for ${tarball_name}..."
        if command -v sha256sum >/dev/null 2>&1; then
            actual_hash="$(sha256sum "${tarball_path}" | awk '{print $1}')"
        elif command -v openssl >/dev/null 2>&1; then
            actual_hash="$(openssl dgst -r -sha256 "${tarball_path}" | awk '{print $1}')"
        else
            die "Neither sha256sum nor openssl found to verify SHA256 checksum."
        fi
    elif expected_hash="$(parse_stage3_digest "${digests_file}" "BLAKE2B" "${tarball_name}")" && [[ -n "${expected_hash}" ]]; then
        verified_algo="BLAKE2B"
        log_info "Verifying BLAKE2B checksum for ${tarball_name}..."
        if command -v b2sum >/dev/null 2>&1; then
            actual_hash="$(b2sum "${tarball_path}" | awk '{print $1}')"
        else
            die "b2sum not found to verify BLAKE2B checksum."
        fi
    else
        die "Could not find SHA512, SHA256, or BLAKE2B entry for ${tarball_name} in .DIGESTS file."
    fi

    if [[ "${expected_hash}" != "${actual_hash}" ]]; then
        die "${verified_algo} mismatch for ${tarball_name}! Expected: ${expected_hash}, Got: ${actual_hash}"
    fi
    log_ok "${verified_algo} checksum verified."

    # Optional GPG verification when Gentoo release keyring is present
    if command -v gpg >/dev/null 2>&1; then
        local keyring="/usr/share/openpgp-keys/gentoo-release.asc"
        if [[ -f "${keyring}" ]]; then
            log_info "Verifying GPG signature on .DIGESTS using ${keyring}..."
            gpg --import "${keyring}" >/dev/null 2>&1 || true
            if gpg --verify "${digests_file}" >/dev/null 2>&1; then
                log_ok "GPG signature verified."
            else
                log_warn "GPG signature verification failed or key untrusted; ${verified_algo} digest passed."
            fi
        else
            log_warn "Gentoo OpenPGP keyring not found at ${keyring}; skipping GPG verification (${verified_algo} verified)."
        fi
    fi

    log_info "Extracting ${tarball_name} into ${MOUNTPOINT}..."
    run_cmd tar xpvf "${stage3_dir}/${tarball_name}" --xattrs-include='*.*' --numeric-owner -C "${MOUNTPOINT}"
    run_cmd rm -f "${stage3_dir}/${tarball_name}" "${stage3_dir}/${tarball_name}.DIGESTS"
    log_ok "Stage3 extracted successfully."
}
