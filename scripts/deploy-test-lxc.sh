#!/usr/bin/env bash
set -euo pipefail

ssh -o StrictHostKeyChecking=yes root@192.168.50.11 'bash -s' <<'REMOTE'
set -euo pipefail

CTID=9100

if pct status "$CTID" >/dev/null 2>&1; then
    echo "Container $CTID already exists"
    exit 1
fi

pveam update

TEMPLATE=$(pveam available --section system |
    awk '$2 ~ /^debian-13-standard_/ {print $2}' |
    sort -V | tail -n 1)

test -n "$TEMPLATE"

pveam download local "$TEMPLATE"

pct create "$CTID" "local:vztmpl/$TEMPLATE" \
    --hostname sdi-test-lxc \
    --ostype debian \
    --cores 1 \
    --memory 512 \
    --swap 256 \
    --rootfs local-lvm:4 \
    --unprivileged 1 \
    --net0 name=eth0,bridge=vmbr0,ip=dhcp,type=veth \
    --onboot 0

pct start "$CTID"

echo "=== CONTAINER STATUS ==="
pct status "$CTID"

echo "=== GUEST OS ==="
pct exec "$CTID" -- cat /etc/os-release
REMOTE
