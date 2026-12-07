#!/usr/bin/env bash
# steps/10_desktop.sh - GPU drivers, Desktop Environment / Window Manager, Display Manager, gaming, extra packages

# Pure generator: outputs /etc/portage/package.use/gaming content
# Args: <effective_gpu>
generate_gaming_package_use() {
    local gpu="${1:-none}"
    cat <<EOF
# Targeted 32-bit multilib & Vulkan USE flags for native Gentoo gaming
media-libs/mesa abi_x86_32 vulkan
media-libs/vulkan-loader abi_x86_32
games-util/gamemode abi_x86_32
games-util/mangohud abi_x86_32
EOF
    if [[ "${gpu}" == "nvidia" ]]; then
        printf 'x11-drivers/nvidia-drivers abi_x86_32\n'
    fi
    if [[ "${AUDIO_STACK:-pipewire}" == "pipewire" ]]; then
        printf 'media-video/pipewire abi_x86_32\n'
    fi
}

_configure_greetd() {
    local session_cmd="$1"
    local greetd_conf
    greetd_conf="$(cat <<EOF
[terminal]
vt = 1

[default_session]
command = "tuigreet --time --remember --cmd ${session_cmd}"
user = "greetd"
EOF
)"
    write_target_file "/etc/greetd/config.toml" "${greetd_conf}" 0644
}

step_10_desktop() {
    # 1. GPU drivers
    local effective_gpu="${GPU_DRIVER}"
    if [[ "${effective_gpu}" == "auto" ]]; then
        effective_gpu="$(detect_gpu_driver)"
    fi

    # Pre-seed 32-bit multilib GPU/Vulkan/PipeWire USE flags before emerging drivers
    if [[ "${ENABLE_GAMING:-no}" == "yes" ]]; then
        local gaming_use
        gaming_use="$(generate_gaming_package_use "${effective_gpu}")"
        write_target_file "/etc/portage/package.use/gaming" "${gaming_use}" 0644
    fi

    case "${effective_gpu}" in
        nvidia)
            log_info "Installing proprietary NVIDIA drivers..."
            run_cmd emerge --noreplace x11-drivers/nvidia-drivers
            ;;
        amdgpu|intel|nouveau|virtio|vmware)
            log_info "Installing Mesa graphics stack for ${effective_gpu}..."
            run_cmd emerge --noreplace media-libs/mesa
            ;;
        none|"")
            log_info "No dedicated GPU driver selected."
            ;;
    esac

    # 2. Desktop Environment / Window Manager
    local de_pkgs=()
    local session_cmd=""

    case "${DESKTOP_ENV}" in
        none)
            log_info "DESKTOP_ENV=none: skipping desktop environment installation."
            ;;
        kde)
            de_pkgs=(kde-plasma/plasma-meta kde-apps/konsole kde-apps/dolphin x11-misc/xdg-utils)
            session_cmd="startplasma-wayland"
            ;;
        gnome)
            de_pkgs=(gnome-base/gnome-light x11-misc/xdg-utils)
            session_cmd="gnome-session"
            ;;
        hyprland)
            # Ensure guru overlay is available if Hyprland is not in ::gentoo
            log_info "Enabling guru repository (if needed) for Hyprland..."
            run_cmd emerge --noreplace app-eselect/eselect-repository dev-vcs/git
            run_cmd eselect repository enable guru || true
            run_cmd emaint sync -r guru || true
            de_pkgs=(gui-wm/hyprland gui-apps/waybar gui-apps/wofi x11-terms/foot gui-libs/xdg-desktop-portal-hyprland)
            [[ "${INIT_SYSTEM}" == "openrc" ]] && de_pkgs+=(sys-auth/seatd)
            session_cmd="Hyprland"
            ;;
        sway)
            de_pkgs=(gui-wm/sway gui-apps/waybar gui-apps/fuzzel x11-terms/foot gui-libs/xdg-desktop-portal-wlr)
            [[ "${INIT_SYSTEM}" == "openrc" ]] && de_pkgs+=(sys-auth/seatd)
            session_cmd="sway"
            ;;
        xfce)
            de_pkgs=(xfce-base/xfce4-meta x11-terms/xfce4-terminal x11-base/xorg-server)
            session_cmd="startxfce4"
            ;;
    esac

    if (( ${#de_pkgs[@]} > 0 )); then
        log_info "Installing desktop environment (${DESKTOP_ENV}): ${de_pkgs[*]}"
        run_cmd emerge --noreplace "${de_pkgs[@]}"
        if [[ "${INIT_SYSTEM}" == "openrc" ]] && [[ "${DESKTOP_ENV}" == "hyprland" || "${DESKTOP_ENV}" == "sway" ]]; then
            enable_service "seatd" "default"
            run_cmd usermod -aG seat "${USERNAME}" || true
        fi
    fi

    # 3. Display Manager
    local effective_dm
    effective_dm="$(resolve_display_manager "${DESKTOP_ENV}" "${DISPLAY_MANAGER}")"

    case "${effective_dm}" in
        sddm)
            run_cmd emerge --noreplace gui-apps/sddm
            if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
                enable_service "sddm" "default"
            else
                run_cmd emerge --noreplace gui-libs/display-manager-init
                write_target_file "/etc/conf.d/display-manager" 'DISPLAYMANAGER="sddm"' 0644
                enable_service "display-manager" "default"
            fi
            ;;
        gdm)
            run_cmd emerge --noreplace gnome-base/gdm
            enable_service "gdm" "default"
            ;;
        greetd)
            run_cmd emerge --noreplace gui-apps/greetd gui-apps/tuigreet
            _configure_greetd "${session_cmd:-/bin/bash}"
            enable_service "greetd" "default"
            ;;
        lightdm)
            run_cmd emerge --noreplace x11-misc/lightdm x11-misc/lightdm-gtk-greeter
            if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
                enable_service "lightdm" "default"
            else
                run_cmd emerge --noreplace gui-libs/display-manager-init
                write_target_file "/etc/conf.d/display-manager" 'DISPLAYMANAGER="lightdm"' 0644
                enable_service "display-manager" "default"
            fi
            ;;
        none|"")
            log_info "No display manager enabled."
            ;;
    esac

    # 4. Optional Native Gaming stack (steam-overlay + Vulkan + GameMode + MangoHud)
    if [[ "${ENABLE_GAMING:-no}" == "yes" ]]; then
        log_info "Configuring native gaming stack (steam-overlay, Vulkan, GameMode, MangoHud, Steam)..."

        local gaming_keywords
        gaming_keywords="$(cat <<EOF
games-util/steam-launcher ~amd64
games-util/steam-devices ~amd64
games-util/mangohud ~amd64
games-util/gamemode ~amd64
EOF
)"
        write_target_file "/etc/portage/package.accept_keywords/gaming" "${gaming_keywords}" 0644
        write_target_file "/etc/portage/package.license/gaming" "games-util/steam-launcher ValveSteamLicense" 0644

        run_cmd emerge --noreplace app-eselect/eselect-repository dev-vcs/git
        run_cmd eselect repository enable steam-overlay || true
        run_cmd emaint sync -r steam-overlay || true

        run_cmd emerge --noreplace --autounmask --autounmask-write --autounmask-continue=y \
            media-libs/vulkan-loader \
            games-util/gamemode \
            games-util/mangohud \
            games-util/steam-devices \
            games-util/steam-launcher

        if [[ "${DRY_RUN}" -eq 1 ]]; then
            log_info "[DRY-RUN] usermod -aG gamemode ${USERNAME}"
        elif getent group gamemode >/dev/null 2>&1; then
            run_cmd usermod -aG gamemode "${USERNAME}" || true
        fi
    fi

    # 5. Extra user-requested packages
    if [[ -n "${EXTRA_PACKAGES:-}" ]]; then
        local -a extra_arr=()
        read -r -a extra_arr <<< "${EXTRA_PACKAGES}"
        if (( ${#extra_arr[@]} > 0 )); then
            log_info "Installing extra packages: ${extra_arr[*]}"
            run_cmd emerge --noreplace "${extra_arr[@]}"
        fi
    fi

    # 6. Optional gpkg Package Manager TUI (/opt/gpkg/venv + /usr/local/bin/gpkg + eix)
    if [[ "${ENABLE_PKG_TUI:-yes}" == "yes" ]]; then
        log_info "Installing gpkg (Gentoo Package Manager TUI) and eix..."
        local gpkg_installer="${CHROOT_WORKDIR:-/var/lib/gentoo-installer}/gpkg/install.sh"
        if [[ "${DRY_RUN}" -eq 1 ]]; then
            log_info "[DRY-RUN] bash ${gpkg_installer} --from-installer"
        elif [[ -f "${gpkg_installer}" ]]; then
            run_cmd bash "${gpkg_installer}" --from-installer
        else
            log_warn "gpkg installer script not found at ${gpkg_installer}; skipping gpkg installation."
        fi
    fi
}
