#!/usr/bin/env bash
# gpkg/install.sh - Standalone installer/uninstaller for gpkg (Gentoo Package Manager TUI)
# Installs gpkg + Textual inside an isolated Python virtualenv (/opt/gpkg/venv)
# and creates a launcher at /usr/local/bin/gpkg without touching Gentoo's system Python.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PREFIX="/opt/gpkg"
BIN_DIR="/usr/local/bin"
INSTALL_EIX=1
FROM_INSTALLER=0
DRY_RUN=0
UNINSTALL=0

usage() {
    cat <<EOF
gpkg Standalone Installer (Gentoo Package Manager TUI)

Usage:
  ./install.sh [options]

Options:
  --prefix <dir>     Installation directory (default: /opt/gpkg)
  --bin-dir <dir>    Launcher directory (default: /usr/local/bin)
  --no-eix           Skip emerging app-portage/eix (fast search index)
  --from-installer   Non-interactive mode (used by gentoo-install.sh)
  --dry-run          Print actions without modifying the system
  --uninstall        Remove gpkg virtualenv and launcher
  -h, --help         Show this help message
EOF
}

log_info()  { printf '[gpkg-install] %s\n' "$*"; }
log_warn()  { printf '[gpkg-install] WARN: %s\n' "$*" >&2; }
log_error() { printf '[gpkg-install] ERROR: %s\n' "$*" >&2; }

run_op() {
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        printf '[DRY-RUN] %s\n' "$*"
        return 0
    fi
    "$@"
}

parse_args() {
    while (( $# > 0 )); do
        case "$1" in
            --prefix)
                [[ $# -ge 2 ]] || { log_error "--prefix requires a path"; exit 1; }
                PREFIX="$2"
                shift 2
                ;;
            --bin-dir)
                [[ $# -ge 2 ]] || { log_error "--bin-dir requires a path"; exit 1; }
                BIN_DIR="$2"
                shift 2
                ;;
            --no-eix)
                INSTALL_EIX=0
                shift
                ;;
            --from-installer)
                FROM_INSTALLER=1
                shift
                ;;
            --dry-run)
                DRY_RUN=1
                shift
                ;;
            --uninstall)
                UNINSTALL=1
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                log_error "Unknown option: $1 (use --help for usage)"
                exit 1
                ;;
        esac
    done
}

require_root_if_needed() {
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        return 0
    fi
    if [[ "${EUID}" -ne 0 ]]; then
        # Allow non-root installs into user-writable custom prefixes
        local check_prefix_parent check_bin_parent
        check_prefix_parent="$(dirname "${PREFIX}")"
        check_bin_parent="$(dirname "${BIN_DIR}")"
        if [[ ! -w "${PREFIX}" && ! -w "${check_prefix_parent}" ]] || [[ ! -w "${BIN_DIR}" && ! -w "${check_bin_parent}" ]]; then
            log_error "Root privileges are required to write to ${PREFIX} and ${BIN_DIR}."
            log_error "Re-run with sudo/doas or pass --prefix and --bin-dir pointing to writable paths."
            exit 1
        fi
    fi
}

do_uninstall() {
    local launcher="${BIN_DIR}/gpkg"
    log_info "Uninstalling gpkg from ${PREFIX} and ${launcher}..."
    run_op rm -f "${launcher}"
    run_op rm -rf "${PREFIX}"
    log_info "gpkg has been uninstalled."
}

do_install() {
    if ! command -v python3 >/dev/null 2>&1; then
        log_error "python3 is required but not found on PATH."
        exit 1
    fi

    if [[ "${DRY_RUN}" -eq 0 ]]; then
        if ! python3 -c "import venv" >/dev/null 2>&1; then
            log_error "Python 'venv' module is missing. Ensure dev-lang/python is built with standard venv support."
            exit 1
        fi
    fi

    local src_dir="${PREFIX}/src"
    local venv_dir="${PREFIX}/venv"
    local launcher="${BIN_DIR}/gpkg"

    log_info "Installing gpkg into ${PREFIX} (launcher: ${launcher})..."

    # 1. Stage package source into PREFIX/src
    run_op mkdir -p "${PREFIX}" "${BIN_DIR}"
    run_op rm -rf "${src_dir}"
    run_op mkdir -p "${src_dir}"
    run_op cp -r "${SCRIPT_DIR}/pyproject.toml" "${SCRIPT_DIR}/README.md" "${SCRIPT_DIR}/gpkg" "${src_dir}/"

    # 2. Create isolated virtualenv (never modifies Gentoo system Python)
    if [[ ! -d "${venv_dir}" || "${DRY_RUN}" -eq 1 ]]; then
        run_op python3 -m venv "${venv_dir}"
    fi

    # 3. Install gpkg + Textual inside the isolated venv
    run_op "${venv_dir}/bin/pip" install --upgrade pip
    run_op "${venv_dir}/bin/pip" install --upgrade "${src_dir}"

    # 4. Write launcher wrapper
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        printf '[DRY-RUN] Write launcher %s -> %s/bin/gpkg\n' "${launcher}" "${venv_dir}"
    else
        cat > "${launcher}" <<EOF
#!/usr/bin/env bash
exec "${venv_dir}/bin/gpkg" "\$@"
EOF
        chmod 0755 "${launcher}"
    fi

    # 5. Optional app-portage/eix for fast search on Gentoo
    if [[ "${INSTALL_EIX}" -eq 1 ]] && command -v emerge >/dev/null 2>&1; then
        if ! command -v eix >/dev/null 2>&1; then
            log_info "Installing app-portage/eix for instant package search..."
            if ! run_op emerge --noreplace app-portage/eix; then
                log_warn "Could not install app-portage/eix; gpkg will fall back to 'emerge --search'."
            elif command -v eix-update >/dev/null 2>&1 || [[ "${DRY_RUN}" -eq 1 ]]; then
                run_op eix-update || log_warn "eix-update returned non-zero; run 'sudo eix-update' later."
            fi
        else
            log_info "eix is already installed."
        fi
    elif [[ "${INSTALL_EIX}" -eq 1 && "${FROM_INSTALLER}" -eq 0 ]]; then
        log_info "emerge not detected (non-Gentoo host); skipping app-portage/eix."
    fi

    log_info "Installation complete! Run 'gpkg' (or 'gpkg --demo' to preview)."
}

main() {
    parse_args "$@"
    require_root_if_needed

    if [[ "${UNINSTALL}" -eq 1 ]]; then
        do_uninstall
    else
        do_install
    fi
}

main "$@"
