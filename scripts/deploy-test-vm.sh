#!/usr/bin/env bash
set -euo pipefail

PUBKEY="$HOME/.ssh/id_ed25519.pub"
test -s "$PUBKEY" || { echo "SSH public key missing"; exit 1; }

scp "$PUBKEY" root@192.168.50.11:/root/sdi-test-vm.pub

ssh root@192.168.50.11 'bash -s' <<'REMOTE'
set -euo pipefail

VMID=9101
IMAGE=/var/lib/vz/template/debian-13-genericcloud-amd64.qcow2
URL=https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2

test -c /dev/kvm || { echo "KVM unavailable"; exit 1; }

if qm status "$VMID" >/dev/null 2>&1; then
    echo "VM $VMID already exists; not modifying it"
    exit 1
fi

mkdir -p /var/lib/vz/template

if [ ! -s "$IMAGE" ]; then
    wget -O "$IMAGE" "$URL"
fi

qm create "$VMID" \
    --name sdi-test-vm \
    --memory 2048 \
    --cores 2 \
    --cpu host \
    --net0 virtio,bridge=vmbr0 \
    --scsihw virtio-scsi-single \
    --serial0 socket \
    --vga serial0

qm disk import "$VMID" "$IMAGE" sdi-rbd

DISK=$(qm config "$VMID" |
    awk '/^unused0:/ {print $2}')

test -n "$DISK"

qm set "$VMID" \
    --scsi0 "$DISK" \
    --ide2 sdi-rbd:cloudinit \
    --boot order=scsi0 \
    --ciuser debian \
    --sshkeys /root/sdi-test-vm.pub \
    --ipconfig0 ip=dhcp

qm start "$VMID"

echo "=== VM STATUS ==="
qm status "$VMID"
qm config "$VMID"
REMOTE
