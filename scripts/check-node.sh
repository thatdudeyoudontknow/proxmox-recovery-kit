#!/usr/bin/env bash
# Run ON a Proxmox node. Read-only. May disclose IPs; inspect before sharing.
set -u
printf '\n=== host + version ===\n'; hostname -f; pveversion
printf '\n=== interfaces ===\n'; ip -br addr
printf '\n=== routes ===\n'; ip route
printf '\n=== bridge config ===\n'; cat /etc/network/interfaces
printf '\n=== disk ===\n'; lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS
printf '\n=== cluster ===\n'; pvecm status || true
printf '\n=== members ===\n'; pvecm nodes || true
printf '\n=== ceph ===\n'; if command -v ceph >/dev/null; then ceph -s || true; else echo 'Ceph niet geïnstalleerd'; fi
printf '\n=== firstboot ===\n'; systemctl status --no-pager sdi-online-init.service || true
printf '\n=== PVE services ===\n'; systemctl is-active pve-cluster pvedaemon pveproxy || true
