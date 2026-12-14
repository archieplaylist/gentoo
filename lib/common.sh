#!/usr/bin/env bash
# lib/common.sh - Logging, dry-run wrapper, secret redaction, checkpoints, and cleanup helpers

# Prevent double-sourcing
if [[ -n "${_GENTOO_COMMON_SH:-}" ]]; then
    return 0
fi
readonly _GENTOO_COMMON_SH=1

# Defaults (may be overridden before sourcing or by CLI flags)
: "${DRY_RUN:=0}"
: "${ASSUME_YES:=0}"
: "${RESUME_MODE:=0}"
: "${MOUNTPOINT:=/mnt/gentoo}"
: "${LOG_FILE:=/tmp/gentoo-install-$(date +%Y%m%d-%H%M%S).log}"
: "${STATE_FILE:=/tmp/gentoo-installer.state}"
: "${INSTALLER_VERSION:=1.0.0}"

# ANSI Colors (disabled if stdout is not a tty)
if [[ -t 1 ]]; then
    readonly C_RESET=$'\033[0m'
    readonly C_BOLD=$'\033[1m'
    readonly C_RED=$'\033[0;31m'
    readonly C_GREEN=$'\033[0;32m'
    readonly C_YELLOW=$'\033[0;33m'
    readonly C_BLUE=$'\033[0;34m'
    readonly C_CYAN=$'\033[0;36m'
else
    readonly C_RESET=""
    readonly C_BOLD=""
    readonly C_RED=""
    readonly C_GREEN=""
    readonly C_YELLOW=""
    readonly C_BLUE=""
    readonly C_CYAN=""
fi

# Redact known secrets from log lines
_redact_secrets() {
    local text="$1"
    local secret
    for secret in "${GENTOO_ROOT_PASS:-}" "${GENTOO_USER_PASS:-}" "${GENTOO_LUKS_PASS:-}"; do
        if [[ -n "${secret}" ]]; then
            text="${text//"${secret}"/[REDACTED]}"
        fi
    done
    printf '%s' "${text}"
}

_log_to_file() {
    local level="$1"
    shift
    local msg
    msg="$(_redact_secrets "$*")"
    if [[ -n "${LOG_FILE:-}" ]]; then
        mkdir -p "$(dirname "${LOG_FILE}")" 2>/dev/null || true
        printf '[%s] [%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${level}" "${msg}" >> "${LOG_FILE}" 2>/dev/null || true
    fi
}

log_info() {
    local msg
    msg="$(_redact_secrets "$*")"
    printf '%s[INFO]%s  %s\n' "${C_BLUE}" "${C_RESET}" "${msg}"
    _log_to_file "INFO" "${msg}"
}

log_ok() {
    local msg
    msg="$(_redact_secrets "$*")"
    printf '%s[OK]%s    %s\n' "${C_GREEN}" "${C_RESET}" "${msg}"
    _log_to_file "OK" "${msg}"
}

log_warn() {
    local msg
    msg="$(_redact_secrets "$*")"
    printf '%s[WARN]%s  %s\n' "${C_YELLOW}" "${C_RESET}" "${msg}" >&2
    _log_to_file "WARN" "${msg}"
}

log_error() {
    local msg
    msg="$(_redact_secrets "$*")"
    printf '%s[ERROR]%s %s\n' "${C_RED}" "${C_RESET}" "${msg}" >&2
    _log_to_file "ERROR" "${msg}"
}

log_step() {
    local title="$1"
    printf '\n%s%s==> %s%s\n' "${C_BOLD}" "${C_CYAN}" "${title}" "${C_RESET}"
    _log_to_file "STEP" "=== ${title} ==="
}

die() {
    log_error "$*"
    exit 1
}

# Execute a command with logging and --dry-run awareness
run_cmd() {
    local cmd_str
    cmd_str="$(printf '%q ' "$@")"
    cmd_str="${cmd_str% }"

    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log_info "[DRY-RUN] ${cmd_str}"
        return 0
    fi

    _log_to_file "CMD" "${cmd_str}"
    "$@"
}

# Run a shell snippet (for pipelines/redirections) with --dry-run awareness
run_shell() {
    local cmd_str="$1"
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log_info "[DRY-RUN] bash -c ${cmd_str}"
        return 0
    fi

    _log_to_file "CMD" "${cmd_str}"
    bash -o pipefail -c "${cmd_str}"
}

# Write content to a file (or log preview in dry-run mode)
write_target_file() {
    local path="$1"
    local content="$2"
    local mode="${3:-0644}"

    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log_info "[DRY-RUN] Would write ${path} (mode ${mode}):"
        local line
        while IFS= read -r line; do
            _log_to_file "DRY-FILE" "  ${path}: ${line}"
        done <<< "${content}"
        return 0
    fi

    mkdir -p "$(dirname "${path}")"
    printf '%s\n' "${content}" > "${path}"
    chmod "${mode}" "${path}"
    _log_to_file "FILE" "Wrote ${path} (mode ${mode})"
}

# Checkpoint / Resume helpers
step_is_done() {
    local step_name="$1"
    [[ "${RESUME_MODE}" -eq 1 ]] && [[ -f "${STATE_FILE}" ]] && grep -Fxq "${step_name}" "${STATE_FILE}"
}

mark_step_done() {
    local step_name="$1"
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log_info "[DRY-RUN] Checkpoint: ${step_name}"
        return 0
    fi
    mkdir -p "$(dirname "${STATE_FILE}")"
    if ! grep -Fxq "${step_name}" "${STATE_FILE}" 2>/dev/null; then
        printf '%s\n' "${step_name}" >> "${STATE_FILE}"
    fi
}

run_step() {
    local step_name="$1"
    local step_title="$2"
    local step_fn="$3"

    if step_is_done "${step_name}"; then
        log_ok "Skipping completed step: ${step_title} (${step_name})"
        return 0
    fi

    log_step "${step_title}"
    "${step_fn}"
    mark_step_done "${step_name}"
    log_ok "Completed step: ${step_title}"
}

# Determine partition device path for a disk + partition number
# e.g., /dev/sda + 1 -> /dev/sda1 ; /dev/nvme0n1 + 1 -> /dev/nvme0n1p1
part_path() {
    local disk="$1"
    local num="$2"
    if [[ "${disk}" =~ [0-9]$ ]]; then
        printf '%sp%s' "${disk}" "${num}"
    else
        printf '%s%s' "${disk}" "${num}"
    fi
}

# Require a command to exist on PATH
require_cmd() {
    local cmd="$1"
    if ! command -v "${cmd}" >/dev/null 2>&1; then
        die "Required command not found: ${cmd}"
    fi
}

# Ensure Gentoo GURU overlay is enabled and synced once when needed
ensure_guru_overlay() {
    if [[ "${_GURU_SYNCED:-0}" -eq 1 ]]; then
        return 0
    fi
    log_info "Enabling Gentoo GURU overlay..."
    run_cmd emerge --noreplace app-eselect/eselect-repository dev-vcs/git
    run_cmd eselect repository enable guru || true
    run_cmd emaint sync -r guru || true
    _GURU_SYNCED=1
}

# Error trap handler
on_error() {
    local exit_code="$1"
    local line_no="$2"
    local src="${3:-unknown}"
    log_error "Installer failed (exit ${exit_code}) at ${src}:${line_no}."
    log_error "Inspect the log file: ${LOG_FILE}"
    log_info "After resolving the issue, you can re-run with --resume to continue from the last checkpoint."
}
