#!/usr/bin/env bash
# steps/05_portage_sync.sh - Sync Portage tree, select profile, set CPU flags, update @world

# Helper to enable a service for OpenRC or systemd
enable_service() {
    local svc="$1"
    local runlevel="${2:-default}"
    if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        run_cmd systemctl enable "${svc}"
    else
        run_cmd rc-update add "${svc}" "${runlevel}"
    fi
}

# Build target eselect profile pattern based on config
resolve_eselect_profile_pattern() {
    local base="default/linux/amd64/23.0"
    if [[ "${LIBC}" == "musl" ]]; then
        if [[ "${STAGE3_VARIANT}" == hardened* ]]; then
            printf '%s/musl/hardened' "${base}"
        else
            printf '%s/musl' "${base}"
        fi
        return 0
    fi

    if [[ "${STAGE3_VARIANT}" == "hardened-nomultilib" ]]; then
        printf '%s/no-multilib/hardened' "${base}"
        return 0
    elif [[ "${STAGE3_VARIANT}" == "hardened" ]]; then
        printf '%s/hardened' "${base}"
        return 0
    fi

    local suffix=""
    [[ "${INIT_SYSTEM}" == "systemd" ]] && suffix="/systemd"

    case "${DESKTOP_ENV}" in
        kde)   printf '%s/desktop/plasma%s' "${base}" "${suffix}" ;;
        gnome) printf '%s/desktop/gnome%s' "${base}" "${suffix}" ;;
        hyprland|sway|xfce)
               printf '%s/desktop%s' "${base}" "${suffix}" ;;
        *)
            if [[ "${STAGE3_VARIANT}" == "desktop" ]]; then
                printf '%s/desktop%s' "${base}" "${suffix}"
            elif [[ "${INIT_SYSTEM}" == "systemd" ]]; then
                printf '%s/systemd' "${base}"
            else
                printf '%s' "${base}"
            fi
            ;;
    esac
}

step_05_portage_sync() {
    log_info "Syncing Gentoo Portage repository via emerge-webrsync..."
    run_cmd emerge-webrsync

    if [[ "${USE_BINHOST}" == "yes" ]] && binhost_is_supported "${LIBC}" "${STAGE3_VARIANT}"; then
        log_info "Initializing binary package trust store (getuto)..."
        run_cmd getuto
    fi

    local profile_pattern
    profile_pattern="$(resolve_eselect_profile_pattern)"
    log_info "Selecting Portage profile matching: ${profile_pattern}"
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log_info "[DRY-RUN] eselect profile set ${profile_pattern}"
    else
        local profile_list
        profile_list="$(eselect profile list)"
        if grep -Fq "${profile_pattern}" <<< "${profile_list}"; then
            run_cmd eselect profile set "${profile_pattern}"
        else
            log_warn "Exact profile '${profile_pattern}' not found; keeping Stage3 default profile."
        fi
    fi

    # Detect and configure CPU_FLAGS_X86
    log_info "Installing app-portage/cpuid2cpuflags..."
    run_cmd emerge --oneshot --noreplace app-portage/cpuid2cpuflags
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log_info "[DRY-RUN] cpuid2cpuflags -> /etc/portage/package.use/00cpu-flags"
    else
        local flags_line
        flags_line="$(cpuid2cpuflags | sed 's/: / /')"
        write_target_file "/etc/portage/package.use/00cpu-flags" "*/* ${flags_line}" 0644
    fi

    log_info "Updating @world (this may take a while depending on binhost/compilation)..."
    run_cmd emerge --verbose --update --deep --newuse @world
}
