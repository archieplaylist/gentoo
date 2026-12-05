#!/usr/bin/env bash
# lib/tui.sh - Interactive TUI abstraction (dialog -> whiptail -> pure Bash ANSI fallback)

if [[ -n "${_GENTOO_TUI_SH:-}" ]]; then
    return 0
fi
readonly _GENTOO_TUI_SH=1

TUI_BACKTITLE="Gentoo Linux Installer v${INSTALLER_VERSION:-1.0.0}"

detect_tui_backend() {
    if [[ -n "${TUI_BACKEND:-}" ]]; then
        printf '%s' "${TUI_BACKEND}"
        return 0
    fi
    if [[ -t 0 ]] && [[ -t 1 ]]; then
        if command -v dialog >/dev/null 2>&1; then
            printf 'dialog'
            return 0
        elif command -v whiptail >/dev/null 2>&1; then
            printf 'whiptail'
            return 0
        fi
    fi
    printf 'ansi'
}

# tui_msgbox <title> <text>
tui_msgbox() {
    local title="$1"
    local text="$2"
    local backend
    backend="$(detect_tui_backend)"

    case "${backend}" in
        dialog)
            dialog --backtitle "${TUI_BACKTITLE}" --title "${title}" --msgbox "${text}" 16 72
            ;;
        whiptail)
            whiptail --backtitle "${TUI_BACKTITLE}" --title "${title}" --msgbox "${text}" 16 72
            ;;
        *)
            printf '\n%s=== %s ===%s\n%s\n\n' "${C_BOLD:-}" "${title}" "${C_RESET:-}" "${text}"
            read -r -p "Press Enter to continue..." _
            ;;
    esac
}

# tui_yesno <title> <prompt> [default_yes|default_no]
tui_yesno() {
    local title="$1"
    local prompt="$2"
    local default="${3:-yes}"
    local backend
    backend="$(detect_tui_backend)"

    case "${backend}" in
        dialog)
            local extra=()
            [[ "${default}" == "no" ]] && extra+=(--defaultno)
            dialog --backtitle "${TUI_BACKTITLE}" --title "${title}" "${extra[@]}" --yesno "${prompt}" 12 72
            return $?
            ;;
        whiptail)
            local extra=()
            [[ "${default}" == "no" ]] && extra+=(--defaultno)
            whiptail --backtitle "${TUI_BACKTITLE}" --title "${title}" "${extra[@]}" --yesno "${prompt}" 12 72
            return $?
            ;;
        *)
            local hint="[Y/n]"
            [[ "${default}" == "no" ]] && hint="[y/N]"
            local ans
            while true; do
                printf '\n%s%s%s\n' "${C_BOLD:-}" "${title}" "${C_RESET:-}"
                read -r -p "${prompt} ${hint}: " ans
                ans="${ans:-${default}}"
                case "${ans,,}" in
                    y|yes) return 0 ;;
                    n|no)  return 1 ;;
                    *)     printf 'Please answer y or n.\n' ;;
                esac
            done
            ;;
    esac
}

# tui_input <title> <prompt> <default_value> -> echoes result on stdout
tui_input() {
    local title="$1"
    local prompt="$2"
    local default_val="${3:-}"
    local backend
    backend="$(detect_tui_backend)"

    case "${backend}" in
        dialog)
            dialog --backtitle "${TUI_BACKTITLE}" --title "${title}" \
                --inputbox "${prompt}" 12 72 "${default_val}" 3>&1 1>&2 2>&3
            ;;
        whiptail)
            whiptail --backtitle "${TUI_BACKTITLE}" --title "${title}" \
                --inputbox "${prompt}" 12 72 "${default_val}" 3>&1 1>&2 2>&3
            ;;
        *)
            local ans
            printf '\n%s=== %s ===%s\n' "${C_BOLD:-}" "${title}" "${C_RESET:-}" >&2
            read -r -p "${prompt} [${default_val}]: " ans
            printf '%s' "${ans:-${default_val}}"
            ;;
    esac
}

# tui_password <title> <prompt> -> echoes password on stdout (confirmed twice)
tui_password() {
    local title="$1"
    local prompt="$2"
    local backend
    backend="$(detect_tui_backend)"
    local p1 p2

    while true; do
        case "${backend}" in
            dialog)
                p1="$(dialog --backtitle "${TUI_BACKTITLE}" --title "${title}" --insecure --passwordbox "${prompt}" 10 72 3>&1 1>&2 2>&3)" || return 1
                p2="$(dialog --backtitle "${TUI_BACKTITLE}" --title "${title}" --insecure --passwordbox "Confirm ${prompt}" 10 72 3>&1 1>&2 2>&3)" || return 1
                ;;
            whiptail)
                p1="$(whiptail --backtitle "${TUI_BACKTITLE}" --title "${title}" --passwordbox "${prompt}" 10 72 3>&1 1>&2 2>&3)" || return 1
                p2="$(whiptail --backtitle "${TUI_BACKTITLE}" --title "${title}" --passwordbox "Confirm ${prompt}" 10 72 3>&1 1>&2 2>&3)" || return 1
                ;;
            *)
                printf '\n%s=== %s ===%s\n' "${C_BOLD:-}" "${title}" "${C_RESET:-}" >&2
                read -r -s -p "${prompt}: " p1; printf '\n' >&2
                read -r -s -p "Confirm ${prompt}: " p2; printf '\n' >&2
                ;;
        esac

        if [[ -z "${p1}" ]]; then
            printf 'Password cannot be empty. Please try again.\n' >&2
            continue
        fi
        if [[ "${p1}" != "${p2}" ]]; then
            printf 'Passwords do not match. Please try again.\n' >&2
            continue
        fi
        printf '%s' "${p1}"
        return 0
    done
}

# tui_menu <title> <prompt> <tag1> <desc1> [<tag2> <desc2> ...] -> echoes chosen tag
tui_menu() {
    local title="$1"
    local prompt="$2"
    shift 2
    local items=("$@")
    local backend
    backend="$(detect_tui_backend)"

    case "${backend}" in
        dialog)
            dialog --backtitle "${TUI_BACKTITLE}" --title "${title}" \
                --menu "${prompt}" 20 76 12 "${items[@]}" 3>&1 1>&2 2>&3
            ;;
        whiptail)
            whiptail --backtitle "${TUI_BACKTITLE}" --title "${title}" \
                --menu "${prompt}" 20 76 12 "${items[@]}" 3>&1 1>&2 2>&3
            ;;
        *)
            local count=$(( ${#items[@]} / 2 ))
            local i idx tag desc choice
            printf '\n%s=== %s ===%s\n%s\n' "${C_BOLD:-}" "${title}" "${C_RESET:-}" "${prompt}" >&2
            for (( i = 0; i < count; i++ )); do
                idx=$(( i * 2 ))
                tag="${items[idx]}"
                desc="${items[idx+1]}"
                printf '  %s%2d)%s %-22s %s\n' "${C_CYAN:-}" "$(( i + 1 ))" "${C_RESET:-}" "${tag}" "${desc}" >&2
            done
            while true; do
                read -r -p "Select option [1-${count}]: " choice
                if [[ "${choice}" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= count )); then
                    idx=$(( (choice - 1) * 2 ))
                    printf '%s' "${items[idx]}"
                    return 0
                fi
                printf 'Invalid selection. Enter a number between 1 and %d.\n' "${count}" >&2
            done
            ;;
    esac
}
