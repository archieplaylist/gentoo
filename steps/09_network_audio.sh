#!/usr/bin/env bash
# steps/09_network_audio.sh - Networking, chrony time sync, zram swap, SSH, PipeWire audio, and printing

step_09_network_audio() {
    # 1. Networking
    case "${NETWORK_MANAGER}" in
        networkmanager)
            log_info "Installing NetworkManager..."
            run_cmd emerge --noreplace net-misc/networkmanager
            enable_service "NetworkManager" "default"
            ;;
        dhcpcd)
            log_info "Installing dhcpcd..."
            run_cmd emerge --noreplace net-misc/dhcpcd
            enable_service "dhcpcd" "default"
            ;;
        iwd)
            log_info "Installing iwd..."
            run_cmd emerge --noreplace net-wireless/iwd
            enable_service "iwd" "default"
            ;;
    esac

    # 2. Time synchronization (chrony)
    log_info "Installing chrony..."
    run_cmd emerge --noreplace net-misc/chrony
    enable_service "chronyd" "default"

    # 3. Optional SSH server
    if [[ "${ENABLE_SSH}" == "yes" ]]; then
        log_info "Enabling OpenSSH server (sshd)..."
        run_cmd emerge --noreplace net-misc/openssh
        enable_service "sshd" "default"
    fi

    # 4. Optional zram swap
    if [[ "${SWAP_TYPE}" == "zram" ]]; then
        if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
            log_info "Installing systemd zram-generator..."
            run_cmd emerge --noreplace sys-apps/zram-generator
            local zram_conf
            zram_conf="$(cat <<EOF
[zram0]
zram-size = min(ram / 2, 8192)
compression-algorithm = zstd
EOF
)"
            write_target_file "/etc/systemd/zram-generator.conf" "${zram_conf}" 0644
        else
            log_info "Installing sys-block/zram-init for OpenRC..."
            run_cmd emerge --noreplace sys-block/zram-init
            enable_service "zram-init" "boot"
        fi
    fi

    # 5. Audio stack (PipeWire)
    if [[ "${AUDIO_STACK}" == "pipewire" ]]; then
        log_info "Installing PipeWire + WirePlumber..."
        write_target_file "/etc/portage/package.use/pipewire" "media-video/pipewire sound-server pipewire-alsa" 0644
        run_cmd emerge --noreplace media-video/pipewire media-video/wireplumber
    fi

    # 6. Optional Printing stack (CUPS + Avahi + Gutenprint + HPLIP)
    if [[ "${ENABLE_PRINTING:-no}" == "yes" ]]; then
        log_info "Installing printing stack (CUPS, Avahi, cups-browsed, Gutenprint, HPLIP)..."
        write_target_file "/etc/portage/package.use/printing" "net-print/cups zeroconf" 0644
        run_cmd emerge --noreplace \
            net-print/cups \
            net-dns/avahi \
            net-print/cups-browsed \
            net-print/gutenprint \
            net-print/hplip

        if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
            local cups_unit="cups.service"
            if [[ "${DRY_RUN}" -eq 0 ]] && [[ ! -f /usr/lib/systemd/system/cups.service ]] && [[ -f /usr/lib/systemd/system/org.cups.cupsd.service ]]; then
                cups_unit="org.cups.cupsd.service"
            fi
            enable_service "${cups_unit}" "default"
        else
            enable_service "cupsd" "default"
        fi
        enable_service "avahi-daemon" "default"
        enable_service "cups-browsed" "default"

        if [[ "${DRY_RUN}" -eq 1 ]]; then
            log_info "[DRY-RUN] usermod -aG lpadmin ${USERNAME}"
        elif getent group lpadmin >/dev/null 2>&1; then
            run_cmd usermod -aG lpadmin "${USERNAME}" || true
        fi
    fi
}
