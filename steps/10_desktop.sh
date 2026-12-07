#!/usr/bin/env bash
# steps/10_desktop.sh - GPU drivers, Desktop Environment, Display Manager, gaming, extra packages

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

    # 2. Desktop Environment
    local de_pkgs=()

    case "${DESKTOP_ENV}" in
        none)
            log_info "DESKTOP_ENV=none: skipping desktop environment installation."
            ;;
        plasma)
            de_pkgs=(kde-plasma/plasma-meta kde-apps/konsole kde-apps/dolphin x11-misc/xdg-utils)
            ;;
        gnome)
            de_pkgs=(gnome-base/gnome-light x11-misc/xdg-utils)
            ;;
        xfce)
            de_pkgs=(xfce-base/xfce4-meta x11-terms/xfce4-terminal x11-base/xorg-server)
            ;;
    esac

    if (( ${#de_pkgs[@]} > 0 )); then
        log_info "Installing desktop environment (${DESKTOP_ENV}): ${de_pkgs[*]}"
        run_cmd emerge --noreplace "${de_pkgs[@]}"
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
