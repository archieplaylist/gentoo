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

# Pure generator: outputs /etc/profile.d/docker-rootless.sh content
generate_docker_rootless_profile() {
    cat <<'EOF'
# Configure DOCKER_HOST for Rootless Docker (non-root users)
if [ "$(id -u)" -ne 0 ]; then
    export DOCKER_HOST="unix://${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/docker.sock"
fi
EOF
}

# Pure generator: outputs /etc/init.d/docker-rootless OpenRC service script
# Args: <username>
generate_docker_rootless_openrc_service() {
    local user="${1:-${USERNAME:-user}}"
    cat <<EOF
#!/sbin/openrc-run
# Rootless Docker daemon managed by OpenRC supervise-daemon

description="Rootless Docker Application Container Engine (${user})"
supervisor="supervise-daemon"
command="/usr/bin/dockerd-rootless.sh"
command_user="${user}"
supervise_daemon_args="--stdout /var/log/docker-rootless.log --stderr /var/log/docker-rootless.log"

depend() {
    need net
    after elogind
}

start_pre() {
    local uid home_dir runtime_dir
    uid="\$(id -u "\${command_user}")"
    home_dir="\$(getent passwd "\${command_user}" | cut -d: -f6)"
    runtime_dir="/run/user/\${uid}"
    checkpath -d -m 0700 -o "\${command_user}:\${command_user}" "\${runtime_dir}"
    checkpath -f -m 0640 -o "\${command_user}:\${command_user}" /var/log/docker-rootless.log
    export HOME="\${home_dir}"
    export XDG_RUNTIME_DIR="\${runtime_dir}"
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
}
EOF
}

# Pure generator: outputs systemd user unit for Rootless Docker
generate_docker_rootless_systemd_unit() {
    cat <<'EOF'
[Unit]
Description=Docker Application Container Engine (Rootless)
Documentation=https://docs.docker.com/go/rootless/

[Service]
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=/usr/bin/dockerd-rootless.sh
ExecReload=/bin/kill -s HUP $MAINPID
TimeoutSec=0
RestartSec=2
Restart=always
StartLimitBurst=3
StartLimitInterval=60s
LimitNOFILE=infinity
LimitNPROC=infinity
LimitCORE=infinity
TasksMax=infinity
Delegate=yes
Type=notify
NotifyAccess=all
KillMode=mixed

[Install]
WantedBy=default.target
EOF
}

step_10_desktop() {
    # 1. GPU drivers
    local effective_gpu="${GPU_DRIVER}"
    if [[ "${effective_gpu}" == "auto" ]]; then
        effective_gpu="$(detect_gpu_driver)"
    fi

    # Pre-seed 32-bit multilib GPU/Vulkan/PipeWire USE flags before emerging drivers
    if is_gaming_enabled; then
        local gaming_use
        gaming_use="$(generate_gaming_package_use "${effective_gpu}")"
        write_target_file "/etc/portage/package.use/gaming" "${gaming_use}" 0644
    fi

    case "${effective_gpu}" in
        nvidia)
            log_info "Installing proprietary NVIDIA drivers..."
            run_cmd emerge --noreplace x11-drivers/nvidia-drivers
            ;;
        intel)
            log_info "Installing Mesa + Intel VA-API media drivers..."
            local intel_pkgs=(media-libs/mesa media-libs/libva-intel-media-driver)
            if is_gaming_enabled; then
                intel_pkgs+=(dev-libs/intel-compute-runtime)
            fi
            run_cmd emerge --noreplace "${intel_pkgs[@]}" || run_cmd emerge --noreplace media-libs/mesa
            ;;
        amdgpu|nouveau|virtio|vmware)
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
        de_pkgs+=(media-fonts/noto-cjk media-fonts/noto-emoji)
        log_info "Installing desktop environment (${DESKTOP_ENV}) and CJK/emoji fonts: ${de_pkgs[*]}"
        run_cmd emerge --noreplace "${de_pkgs[@]}"
        if [[ "${DRY_RUN}" -eq 1 ]] || command -v fc-cache >/dev/null 2>&1; then
            run_cmd fc-cache -fv || true
        fi
        # OpenRC desktop sessions (XFCE / Plasma) require dbus + elogind running
        if [[ "${INIT_SYSTEM}" == "openrc" ]]; then
            enable_service "dbus" "default"
            enable_service "elogind" "boot"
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

    # 4. Optional Native Gaming stack (steam-overlay + Vulkan + GameMode + MangoHud + gamescope)
    if is_gaming_enabled; then
        log_info "Configuring native gaming stack (steam-overlay, Vulkan, GameMode, MangoHud, gamescope, Steam)..."

        local gaming_keywords
        gaming_keywords="$(cat <<EOF
games-util/steam-launcher ~amd64
games-util/steam-devices ~amd64
games-util/mangohud ~amd64
games-util/gamemode ~amd64
gui-wm/gamescope ~amd64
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
            gui-wm/gamescope \
            games-util/steam-devices \
            games-util/steam-launcher

        if [[ "${DRY_RUN}" -eq 1 ]]; then
            log_info "[DRY-RUN] usermod -aG gamemode,input ${USERNAME}"
        else
            getent group gamemode >/dev/null 2>&1 && { run_cmd usermod -aG gamemode "${USERNAME}" || true; }
            getent group input >/dev/null 2>&1 && { run_cmd usermod -aG input "${USERNAME}" || true; }
        fi
    fi

    # 5. Optional Rootless Docker stack
    if [[ "${ENABLE_DOCKER_ROOTLESS:-no}" == "yes" ]]; then
        log_info "Installing & configuring Rootless Docker for user '${USERNAME}'..."
        run_cmd emerge --noreplace \
            app-containers/docker \
            app-containers/docker-cli \
            app-containers/docker-compose \
            sys-apps/rootlesskit \
            app-containers/slirp4netns \
            sys-fs/fuse-overlayfs

        # Allocate subordinate UID/GID ranges required by rootlesskit/newuidmap
        if [[ "${DRY_RUN}" -eq 1 ]]; then
            log_info "[DRY-RUN] Configure /etc/subuid and /etc/subgid (100000:65536) for ${USERNAME}"
        else
            if ! grep -q "^${USERNAME}:" /etc/subuid 2>/dev/null || ! grep -q "^${USERNAME}:" /etc/subgid 2>/dev/null; then
                run_cmd usermod --add-subuids 100000-165535 --add-subgids 100000-165535 "${USERNAME}"
            fi
        fi

        local docker_profile
        docker_profile="$(generate_docker_rootless_profile)"
        write_target_file "/etc/profile.d/docker-rootless.sh" "${docker_profile}" 0644

        if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
            local user_unit_dir="/home/${USERNAME}/.config/systemd/user"
            local docker_unit
            docker_unit="$(generate_docker_rootless_systemd_unit)"
            write_target_file "${user_unit_dir}/docker.service" "${docker_unit}" 0644
            if [[ "${DRY_RUN}" -eq 1 ]]; then
                log_info "[DRY-RUN] Enable systemd user service docker.service and lingering for ${USERNAME}"
            else
                mkdir -p "${user_unit_dir}/default.target.wants"
                ln -sf "../docker.service" "${user_unit_dir}/default.target.wants/docker.service"
                chown -R "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.config"
                write_target_file "/var/lib/systemd/linger/${USERNAME}" "" 0644
            fi
        else
            local openrc_svc
            openrc_svc="$(generate_docker_rootless_openrc_service "${USERNAME}")"
            write_target_file "/etc/init.d/docker-rootless" "${openrc_svc}" 0755
            enable_service "docker-rootless" "default"
        fi
    fi

    # 6. Optional Flatpak + Flathub remote
    if [[ "${ENABLE_FLATPAK:-no}" == "yes" ]]; then
        log_info "Installing Flatpak and configuring Flathub remote..."
        run_cmd emerge --noreplace sys-apps/flatpak
        run_cmd flatpak remote-add --if-not-exists --system flathub https://dl.flathub.org/repo/flathub.flatpakrepo
    fi

    # 7. Extra user-requested packages
    if [[ -n "${EXTRA_PACKAGES:-}" ]]; then
        local -a extra_arr=()
        read -r -a extra_arr <<< "${EXTRA_PACKAGES}"
        if (( ${#extra_arr[@]} > 0 )); then
            log_info "Installing extra packages: ${extra_arr[*]}"
            run_cmd emerge --noreplace "${extra_arr[@]}"
        fi
    fi

    # 8. Optional gpkg Package Manager TUI (/opt/gpkg/venv + /usr/local/bin/gpkg + eix)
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

    # 9. Optional gsvc Service Manager TUI (/opt/gsvc/venv + /usr/local/bin/gsvc)
    if [[ "${ENABLE_SVC_TUI:-yes}" == "yes" ]]; then
        log_info "Installing gsvc (OpenRC & systemd Service Manager TUI)..."
        local gsvc_installer="${CHROOT_WORKDIR:-/var/lib/gentoo-installer}/gsvc/install.sh"
        if [[ "${DRY_RUN}" -eq 1 ]]; then
            log_info "[DRY-RUN] bash ${gsvc_installer} --from-installer"
        elif [[ -f "${gsvc_installer}" ]]; then
            run_cmd bash "${gsvc_installer}" --from-installer
        else
            log_warn "gsvc installer script not found at ${gsvc_installer}; skipping gsvc installation."
        fi
    fi
}
