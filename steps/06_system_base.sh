#!/usr/bin/env bash
# steps/06_system_base.sh - Timezone, locales, hostname, users, sudo/doas, firmware & microcode

step_06_system_base() {
    # 1. Timezone
    log_info "Setting timezone to ${TIMEZONE}..."
    if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        run_cmd ln -sf "../usr/share/zoneinfo/${TIMEZONE}" /etc/localtime
    else
        write_target_file "/etc/timezone" "${TIMEZONE}" 0644
        run_cmd emerge --config sys-libs/timezone-data
    fi

    # 2. Locales (glibc only; musl uses C.UTF-8 natively)
    if [[ "${LIBC}" == "glibc" ]]; then
        log_info "Generating locale ${LOCALE}..."
        local locale_gen_content
        locale_gen_content="$(cat <<EOF
C.UTF-8 UTF-8
${LOCALE} UTF-8
EOF
)"
        write_target_file "/etc/locale.gen" "${locale_gen_content}" 0644
        run_cmd locale-gen
        if [[ "${DRY_RUN}" -eq 0 ]]; then
            local locale_list locale_target
            locale_list="$(eselect locale list)"
            locale_target="$(awk -v l="${LOCALE}" 'tolower($2) ~ tolower(l) { gsub(/[\[\]]/, "", $1); print $1; exit }' <<< "${locale_list}")"
            if [[ -n "${locale_target}" ]]; then
                run_cmd eselect locale set "${locale_target}"
            fi
        else
            log_info "[DRY-RUN] eselect locale set ${LOCALE}"
        fi
    else
        log_info "musl profile detected; using native C.UTF-8 locale."
    fi

    # 3. Hostname & /etc/hosts
    log_info "Setting hostname to ${HOSTNAME}..."
    write_target_file "/etc/hostname" "${HOSTNAME}" 0644
    if [[ "${INIT_SYSTEM}" == "openrc" ]]; then
        write_target_file "/etc/conf.d/hostname" "hostname=\"${HOSTNAME}\"" 0644
        write_target_file "/etc/conf.d/keymaps" "keymap=\"${KEYMAP}\"" 0644
    else
        write_target_file "/etc/vconsole.conf" "KEYMAP=${KEYMAP}" 0644
    fi

    local hosts_content
    hosts_content="$(cat <<EOF
127.0.0.1       localhost
::1             localhost
127.0.1.1       ${HOSTNAME}.localdomain ${HOSTNAME}
EOF
)"
    write_target_file "/etc/hosts" "${hosts_content}" 0644

    # 4. Root password & regular user
    log_info "Configuring root and user '${USERNAME}'..."
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log_info "[DRY-RUN] chpasswd root"
        log_info "[DRY-RUN] useradd -m -G wheel,audio,video,input,plugdev -s /bin/bash ${USERNAME}"
        log_info "[DRY-RUN] chpasswd ${USERNAME}"
    else
        printf 'root:%s\n' "${GENTOO_ROOT_PASS}" | chpasswd
        if ! id -u "${USERNAME}" >/dev/null 2>&1; then
            local desired_groups=(wheel audio video input plugdev)
            local existing_groups=()
            local grp
            for grp in "${desired_groups[@]}"; do
                if getent group "${grp}" >/dev/null 2>&1; then
                    existing_groups+=("${grp}")
                fi
            done
            if (( ${#existing_groups[@]} > 0 )); then
                local group_list
                group_list="$(IFS=','; printf '%s' "${existing_groups[*]}")"
                useradd -m -G "${group_list}" -s /bin/bash "${USERNAME}"
            else
                useradd -m -s /bin/bash "${USERNAME}"
            fi
        fi
        printf '%s:%s\n' "${USERNAME}" "${GENTOO_USER_PASS}" | chpasswd
        # Immediately remove temporary secrets file inside chroot
        if [[ -n "${CHROOT_SECRETS_FILE:-}" ]] && [[ -f "${CHROOT_SECRETS_FILE}" ]]; then
            rm -f "${CHROOT_SECRETS_FILE}"
        fi
    fi

    # 5. Privilege escalation (sudo or doas)
    if [[ "${PRIV_ESC}" == "doas" ]]; then
        run_cmd emerge --noreplace app-admin/doas
        write_target_file "/etc/doas.conf" "permit persist :wheel" 0600
    else
        run_cmd emerge --noreplace app-admin/sudo
        write_target_file "/etc/sudoers.d/10-wheel" "%wheel ALL=(ALL:ALL) ALL" 0440
    fi

    # 6. Firmware, microcode & filesystem tools
    local base_pkgs=(sys-kernel/linux-firmware sys-fs/dosfstools)
    local cpu_vendor
    cpu_vendor="$(detect_cpu_vendor)"
    if [[ "${cpu_vendor}" == "intel" ]]; then
        base_pkgs+=(sys-firmware/intel-microcode)
    fi
    if [[ "${FILESYSTEM}" == "btrfs" ]]; then
        base_pkgs+=(sys-fs/btrfs-progs)
    elif [[ "${FILESYSTEM}" == "xfs" ]]; then
        base_pkgs+=(sys-fs/xfsprogs)
    fi
    if [[ "${ENCRYPT_ROOT}" == "yes" ]]; then
        base_pkgs+=(sys-fs/cryptsetup)
    fi

    log_info "Installing firmware and filesystem utilities: ${base_pkgs[*]}"
    run_cmd emerge --noreplace "${base_pkgs[@]}"

    if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        run_cmd systemd-machine-id-setup
    fi
}
