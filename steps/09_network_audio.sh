#!/usr/bin/env bash
# steps/09_network_audio.sh - Networking, chrony time sync, zram swap, SSH, and PipeWire audio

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
}
