#!/usr/bin/env bash
# steps/10c_apps_home.sh - App groups (Portage/GURU/Flatpak/npm) and user home dotfiles/scripts

# Pure resolver: populates global arrays RESOLVED_PORTAGE_PKGS, RESOLVED_GURU_PKGS, RESOLVED_FLATPAK_APPS
resolve_app_group_packages() {
    RESOLVED_PORTAGE_PKGS=()
    RESOLVED_GURU_PKGS=()
    RESOLVED_FLATPAK_APPS=()

    # Base CLI & fonts (matching NixOS base.nix + apps.nix core)
    if [[ "${APP_GROUP_BASE:-no}" == "yes" ]]; then
        RESOLVED_PORTAGE_PKGS+=(
            net-misc/curl
            net-misc/wget
            sys-apps/ripgrep
            app-arch/unzip
            app-arch/zip
            app-arch/unrar
            app-misc/jq
            net-misc/aria2
            sys-apps/bat
            sys-process/btop
            sys-fs/exfatprogs
            sys-fs/ntfs3g
            app-misc/fastfetch
            app-arch/file-roller
            app-shells/fzf
            sys-apps/smartmontools
            media-fonts/noto
            media-fonts/liberation-fonts
            media-fonts/symbols-nerd-font
        )
        RESOLVED_GURU_PKGS+=(
            app-shells/direnv
            sys-apps/rpi-imager
            sci-libs/dcmtk
        )
    fi

    # Browsers
    if [[ "${APP_GROUP_BROWSERS:-no}" == "yes" ]]; then
        RESOLVED_PORTAGE_PKGS+=(
            www-client/firefox-bin
            www-client/vivaldi
        )
    fi

    # Media
    if [[ "${APP_GROUP_MEDIA:-no}" == "yes" ]]; then
        RESOLVED_PORTAGE_PKGS+=(
            media-video/ffmpeg
            media-video/mpv
            media-video/vlc
            net-misc/yt-dlp
            net-p2p/qbittorrent
        )
    fi

    # Office (Portage LibreOffice-bin + Flathub OnlyOffice, Joplin, Zoom)
    if [[ "${APP_GROUP_OFFICE:-no}" == "yes" ]]; then
        RESOLVED_PORTAGE_PKGS+=(app-office/libreoffice-bin)
        RESOLVED_FLATPAK_APPS+=(
            org.onlyoffice.desktopeditors
            net.cozic.joplin_desktop
            us.zoom.Zoom
        )
    fi

    # Comms (Flathub Discord)
    if [[ "${APP_GROUP_COMMS:-no}" == "yes" ]]; then
        RESOLVED_FLATPAK_APPS+=(com.discordapp.Discord)
    fi

    # Editor (VSCode)
    if [[ "${APP_GROUP_EDITOR:-no}" == "yes" ]]; then
        RESOLVED_PORTAGE_PKGS+=(app-editors/vscode)
    fi

    # Dev toolchain
    if [[ "${APP_GROUP_DEV:-no}" == "yes" ]]; then
        RESOLVED_PORTAGE_PKGS+=(
            sys-apps/fd
            sys-devel/gcc
            dev-util/github-cli
            dev-vcs/git
            dev-lang/go
            dev-build/make
            net-libs/nodejs
            dev-lang/python
            sys-apps/ripgrep
        )
        RESOLVED_GURU_PKGS+=(
            dev-vcs/lazygit
            sys-apps/pnpm-bin
        )
    fi

    # Gaming extras (Flathub Heroic, Bottles, ProtonPlus; Steam/GameMode/MangoHud/gamescope in 10_desktop.sh)
    if is_gaming_enabled; then
        RESOLVED_FLATPAK_APPS+=(
            com.heroicgameslauncher.hgl
            com.usebottles.bottles
            com.vysp3r.ProtonPlus
        )
    fi

    # Work apps
    if [[ "${APP_GROUP_WORK:-no}" == "yes" ]]; then
        RESOLVED_PORTAGE_PKGS+=(
            www-client/chromium
            dev-db/dbeaver-bin
            net-ftp/filezilla
            net-misc/remmina
        )
    fi

    # AI coding agents (nodejs in Portage; pi-coding-agent & opencode installed via npm/upstream)
    if [[ "${APP_GROUP_AI:-no}" == "yes" ]]; then
        RESOLVED_PORTAGE_PKGS+=(
            net-libs/nodejs
            x11-misc/xdg-utils
        )
    fi

    # Moonlight client (Flathub)
    if [[ "${ENABLE_MOONLIGHT:-no}" == "yes" ]]; then
        RESOLVED_FLATPAK_APPS+=(com.moonlight_stream.Moonlight)
    fi

    # EasyEffects (bare-metal desktop only)
    if [[ "${ENABLE_EASYEFFECTS:-no}" == "yes" && "${IS_VM:-no}" != "yes" && "${DESKTOP_ENV:-none}" != "none" ]]; then
        RESOLVED_PORTAGE_PKGS+=(media-sound/easyeffects)
    fi

    # Append explicit FLATPAK_APPS from config
    if [[ -n "${FLATPAK_APPS:-}" ]]; then
        local app
        for app in ${FLATPAK_APPS}; do
            RESOLVED_FLATPAK_APPS+=("${app}")
        done
    fi
}

# Pure generator: outputs ~/.bashrc.d/10-gentoo-installer.sh
generate_user_bashrc_snippet() {
    cat <<'EOF'
# Managed by Gentoo Linux Installer (adapted from NixOS home/core.nix)
export PATH="$HOME/.local/bin:$HOME/.local/share/npm-global/bin:$PATH"

alias ls='ls --color=auto'
alias ll='ls -lha'
alias grep='grep --color=auto'
alias ff='fastfetch'

if command -v direnv >/dev/null 2>&1; then
    eval "$(direnv hook bash)"
fi
EOF
    if [[ "${APP_GROUP_EDITOR:-no}" == "yes" ]]; then
        cat <<'EOF'

export EDITOR="code --wait"
export VISUAL="code --wait"
EOF
    fi
    if [[ "${APP_GROUP_AI:-no}" == "yes" ]]; then
        printf '\nexport PI_TELEMETRY="0"\n'
    fi
    if [[ "${WORK_ALIASES:-no}" == "yes" ]]; then
        printf '\nalias websvr-restart="cd ~/Documents/test-folder/websvr && sudo docker compose up -d --force-recreate"\n'
    fi
}

# Pure generator: outputs ~/.gitconfig
generate_user_gitconfig() {
    cat <<EOF
[user]
	name = ${GIT_NAME:-${USERNAME}}
	email = ${GIT_EMAIL:-${USERNAME}@localhost}
[init]
	defaultBranch = main
[push]
	autoSetupRemote = true
[core]
	excludesfile = ~/.config/git/ignore
EOF
}

# Pure generator: outputs ~/.config/MangoHud/MangoHud.conf
generate_mangohud_conf() {
    cat <<'EOF'
gpu_stats
cpu_stats
fps
frametime
temperature
EOF
}

# Pure generator: outputs ~/.config/autostart/easyeffects-service.desktop
generate_easyeffects_autostart() {
    cat <<'EOF'
[Desktop Entry]
Type=Application
Name=EasyEffects Service
Comment=EasyEffects audio effects for PipeWire
Exec=easyeffects --gapplication-service
X-GNOME-Autostart-enabled=true
EOF
}

_install_asset_file() {
    local src="$1"
    local dst="$2"
    local mode="${3:-0644}"
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log_info "[DRY-RUN] Copy asset ${src} -> ${dst} (mode ${mode})"
        return 0
    fi
    if [[ ! -f "${src}" ]]; then
        log_warn "Asset not found: ${src}"
        return 0
    fi
    mkdir -p "$(dirname "${dst}")"
    cp "${src}" "${dst}"
    chmod "${mode}" "${dst}"
}

_install_asset_dir() {
    local src="$1"
    local dst="$2"
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log_info "[DRY-RUN] Copy asset dir ${src} -> ${dst}"
        return 0
    fi
    if [[ ! -d "${src}" ]]; then
        log_warn "Asset directory not found: ${src}"
        return 0
    fi
    mkdir -p "${dst}"
    cp -r "${src}/." "${dst}/"
}

step_10c_apps_home() {
    local assets_dir="${INSTALLER_ASSETS_DIR:-${CHROOT_WORKDIR:-/var/lib/gentoo-installer}/assets}"
    local user_home="/home/${USERNAME}"

    # 1. Resolve and install Portage + GURU + Flatpak app groups
    resolve_app_group_packages

    if (( ${#RESOLVED_PORTAGE_PKGS[@]} > 0 )); then
        # Deduplicate while preserving order
        local -a dedup_portage=()
        local pkg seen
        for pkg in "${RESOLVED_PORTAGE_PKGS[@]}"; do
            seen=0
            for existing in "${dedup_portage[@]:-}"; do
                [[ "${existing}" == "${pkg}" ]] && { seen=1; break; }
            done
            (( seen == 0 )) && dedup_portage+=("${pkg}")
        done
        log_info "Installing Portage app group packages (${#dedup_portage[@]} atoms)..."
        run_cmd emerge --noreplace --keep-going "${dedup_portage[@]}" || log_warn "Some Portage app group packages failed; check emerge log."
    fi

    if (( ${#RESOLVED_GURU_PKGS[@]} > 0 )); then
        log_info "Installing GURU overlay packages: ${RESOLVED_GURU_PKGS[*]}"
        ensure_guru_overlay
        local guru_kw=""
        for pkg in "${RESOLVED_GURU_PKGS[@]}"; do
            guru_kw+="${pkg} ~amd64"$'\n'
        done
        write_target_file "/etc/portage/package.accept_keywords/guru-apps" "${guru_kw%$'\n'}" 0644
        if ! run_cmd emerge --noreplace --keep-going "${RESOLVED_GURU_PKGS[@]}"; then
            log_warn "Batch GURU emerge had failures; retrying GURU packages individually..."
            for pkg in "${RESOLVED_GURU_PKGS[@]}"; do
                run_cmd emerge --noreplace "${pkg}" || log_warn "Skipping unavailable/failed GURU package: ${pkg}"
            done
        fi
    fi

    # 2. Install Flathub Flatpaks
    if [[ "${ENABLE_FLATPAK:-no}" == "yes" ]] && (( ${#RESOLVED_FLATPAK_APPS[@]} > 0 )); then
        local -a dedup_fp=()
        local fp existing_fp seen_fp
        for fp in "${RESOLVED_FLATPAK_APPS[@]}"; do
            seen_fp=0
            for existing_fp in "${dedup_fp[@]:-}"; do
                [[ "${existing_fp}" == "${fp}" ]] && { seen_fp=1; break; }
            done
            (( seen_fp == 0 )) && dedup_fp+=("${fp}")
        done
        log_info "Installing Flathub Flatpak apps (${#dedup_fp[@]} apps)..."
        run_cmd flatpak install -y --noninteractive --system flathub "${dedup_fp[@]}" || log_warn "Some Flatpak apps failed to install; retry after reboot."
    fi

    # 3. Install AI coding agents via npm (user-local prefix, no global pollution)
    if [[ "${APP_GROUP_AI:-no}" == "yes" ]]; then
        log_info "Installing AI coding agents (pi-coding-agent, opencode) into ~/.local/share/npm-global..."
        if [[ "${DRY_RUN}" -eq 1 ]]; then
            log_info "[DRY-RUN] su - ${USERNAME} -c 'NPM_CONFIG_PREFIX=\$HOME/.local/share/npm-global npm install -g @mariozechner/pi-coding-agent opencode-ai'"
        elif command -v npm >/dev/null 2>&1; then
            run_cmd su - "${USERNAME}" -c 'mkdir -p "$HOME/.local/share/npm-global" && NPM_CONFIG_PREFIX="$HOME/.local/share/npm-global" npm install -g @mariozechner/pi-coding-agent opencode-ai' || \
                log_warn "npm install for AI agents failed; install manually after reboot."
        else
            log_warn "npm not found; skipping pi-coding-agent/opencode installation."
        fi
    fi

    # 4. Provision user home dotfiles, scripts & presets
    if [[ "${ENABLE_HOME_CONFIGS:-no}" != "yes" ]]; then
        return 0
    fi

    log_info "Provisioning user home configs, scripts, and presets for '${USERNAME}'..."

    # Bashrc drop-in
    write_target_file "${user_home}/.bashrc.d/10-gentoo-installer.sh" "$(generate_user_bashrc_snippet)" 0644
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log_info "[DRY-RUN] Ensure ${user_home}/.bashrc sources ~/.bashrc.d/*.sh"
    else
        touch "${user_home}/.bashrc"
        if ! grep -Fq '.bashrc.d' "${user_home}/.bashrc"; then
            cat >> "${user_home}/.bashrc" <<'EOF'

# Source modular Gentoo installer bashrc snippets
if [ -d "$HOME/.bashrc.d" ]; then
    for _rc in "$HOME/.bashrc.d"/*.sh; do
        [ -r "$_rc" ] && . "$_rc"
    done
    unset _rc
fi
EOF
        fi
    fi

    # Git config & global gitignore
    if [[ -n "${GIT_NAME:-}" || -n "${GIT_EMAIL:-}" ]]; then
        write_target_file "${user_home}/.gitconfig" "$(generate_user_gitconfig)" 0644
    fi
    write_target_file "${user_home}/.config/git/ignore" $'result\n.direnv\n.cache\nnode_modules' 0644

    # VSCode / Vivaldi libsecret keyring flags
    if [[ "${APP_GROUP_EDITOR:-no}" == "yes" ]]; then
        write_target_file "${user_home}/.config/code-flags.conf" "--password-store=gnome-libsecret" 0644
    fi
    if [[ "${APP_GROUP_BROWSERS:-no}" == "yes" ]]; then
        write_target_file "${user_home}/.config/vivaldi-flags.conf" "--password-store=gnome-libsecret" 0644
    fi

    # Fastfetch config
    _install_asset_file "${assets_dir}/fastfetch/config.jsonc" "${user_home}/.config/fastfetch/config.jsonc" 0644

    # Helper scripts (~/.local/bin/{yt,tomp3,stream})
    _install_asset_file "${assets_dir}/scripts/yt" "${user_home}/.local/bin/yt" 0755
    _install_asset_file "${assets_dir}/scripts/tomp3" "${user_home}/.local/bin/tomp3" 0755
    if [[ "${ENABLE_SUNSHINE:-no}" == "yes" ]]; then
        _install_asset_file "${assets_dir}/scripts/stream" "${user_home}/.local/bin/stream" 0755
    fi

    # MangoHud config (gaming)
    if is_gaming_enabled; then
        write_target_file "${user_home}/.config/MangoHud/MangoHud.conf" "$(generate_mangohud_conf)" 0644
    fi

    # EasyEffects presets + autostart (bare-metal desktop)
    if [[ "${ENABLE_EASYEFFECTS:-no}" == "yes" && "${IS_VM:-no}" != "yes" && "${DESKTOP_ENV:-none}" != "none" ]]; then
        _install_asset_dir "${assets_dir}/easyeffects/output" "${user_home}/.config/easyeffects/output"
        _install_asset_dir "${assets_dir}/easyeffects/irs" "${user_home}/.config/easyeffects/irs"
        write_target_file "${user_home}/.config/autostart/easyeffects-service.desktop" "$(generate_easyeffects_autostart)" 0644
    fi

    # AI agent configs & skills (pi + opencode)
    if [[ "${APP_GROUP_AI:-no}" == "yes" ]]; then
        _install_asset_file "${assets_dir}/ai/settings.json" "${user_home}/.pi/agent/settings.json" 0644
        _install_asset_file "${assets_dir}/ai/AGENTS.md" "${user_home}/.pi/agent/AGENTS.md" 0644
        _install_asset_file "${assets_dir}/ai/prompts/review.md" "${user_home}/.pi/agent/prompts/review.md" 0644
        _install_asset_file "${assets_dir}/ai/prompts/commit.md" "${user_home}/.pi/agent/prompts/commit.md" 0644
        _install_asset_file "${assets_dir}/ai/extensions/modes.ts" "${user_home}/.pi/agent/extensions/modes.ts" 0644

        # Clone/update upstream ponytail & caveman skills for pi and opencode
        if [[ "${DRY_RUN}" -eq 1 ]]; then
            log_info "[DRY-RUN] Sync ponytail & caveman skills into ~/.pi/agent/skills and ~/.config/opencode/skills"
        elif command -v git >/dev/null 2>&1; then
            local skills_cache="${user_home}/.local/share/agent-skills-repos"
            mkdir -p "${skills_cache}" "${user_home}/.pi/agent/skills" "${user_home}/.config/opencode/skills"
            local skill_repo skill_url skill_name
            for skill_pair in \
                "ponytail|https://github.com/DietrichGebert/ponytail.git" \
                "caveman|https://github.com/juliusbrussee/caveman.git"; do
                skill_name="${skill_pair%%|*}"
                skill_url="${skill_pair#*|}"
                skill_repo="${skills_cache}/${skill_name}"
                if [[ -d "${skill_repo}/.git" ]]; then
                    git -C "${skill_repo}" pull --ff-only >/dev/null 2>&1 || true
                else
                    git clone --depth 1 "${skill_url}" "${skill_repo}" >/dev/null 2>&1 || true
                fi
                if [[ -d "${skill_repo}/skills/${skill_name}" ]]; then
                    ln -sfn "${skill_repo}/skills/${skill_name}" "${user_home}/.pi/agent/skills/${skill_name}"
                    ln -sfn "${skill_repo}/skills/${skill_name}" "${user_home}/.config/opencode/skills/${skill_name}"
                fi
            done
        fi
    fi

    # Ensure user owns all provisioned home files
    if [[ "${DRY_RUN}" -eq 0 ]] && id -u "${USERNAME}" >/dev/null 2>&1; then
        run_cmd chown -R "${USERNAME}:${USERNAME}" "${user_home}/.bashrc" "${user_home}/.bashrc.d" \
            "${user_home}/.config" "${user_home}/.local" 2>/dev/null || true
        if [[ -f "${user_home}/.gitconfig" ]]; then
            run_cmd chown "${USERNAME}:${USERNAME}" "${user_home}/.gitconfig"
        fi
        if [[ -d "${user_home}/.pi" ]]; then
            run_cmd chown -R "${USERNAME}:${USERNAME}" "${user_home}/.pi"
        fi
    fi
    return 0
}
