#!/usr/bin/env bash
set -euo pipefail

PUBKEY="$HOME/.ssh/id_ed25519.pub"
[[ -s "$PUBKEY" ]] || {
  echo "Missing SSH public key: $PUBKEY" >&2
  exit 1
}

scp -o StrictHostKeyChecking=yes \
  "$PUBKEY" root@192.168.50.11:/root/sdi-auto-vm.pub

ssh -o StrictHostKeyChecking=yes root@192.168.50.11 'bash -s' <<'REMOTE'
set -euo pipefail

CTID=9110
VMID=9111
IMAGE=/var/lib/vz/template/debian-13-genericcloud-amd64.qcow2

echo "=== PREFLIGHT ==="
[[ "$(hostname -s)" == "pve1" ]]
ip -4 addr show vmbr1 | grep -Fq '10.77.0.1/24'
test -c /dev/kvm
test -s "$IMAGE"
test -s /root/sdi-auto-vm.pub

pvesm status | awk '
  $1=="sdi-rbd" && $3=="active" {found=1}
  END {exit !found}
'

TEMPLATE="$(pveam list local | awk '
  $1 ~ /^local:vztmpl\/debian-13-standard_.*_amd64\.tar\.zst$/ {
    print $1
    exit
  }
')"

[[ -n "$TEMPLATE" ]] || {
  echo "Debian 13 LXC template missing"
  exit 1
}

# Refuse to overwrite existing guests or known IP allocations.
if pct status "$CTID" >/dev/null 2>&1 ||
   qm status "$VMID" >/dev/null 2>&1; then
  echo "Guest 9110 or 9111 already exists. Stopping."
  exit 1
fi

if grep -REq '10\.77\.0\.(20|21)/24' \
    /etc/pve/nodes 2>/dev/null; then
  echo "Proposed IP already used in PVE configuration."
  exit 1
fi

for ip in 10.77.0.20 10.77.0.21; do
  if ping -c 1 -W 1 "$ip" >/dev/null 2>&1; then
    echo "IP $ip is responding. Stopping."
    exit 1
  fi
done

echo "=== CREATING LXC 9110 ==="

pct create "$CTID" "$TEMPLATE" \
  --hostname sdi-auto-lxc \
  --ostype debian \
  --cores 1 \
  --memory 512 \
  --swap 256 \
  --rootfs local-lvm:4 \
  --unprivileged 1 \
  --features nesting=1 \
  --net0 name=eth0,bridge=vmbr1,ip=10.77.0.20/24,gw=10.77.0.1,type=veth \
  --nameserver 8.8.8.8 \
  --onboot 0

pct start "$CTID"

echo "=== CREATING QEMU VM 9111 ==="

qm create "$VMID" \
  --name sdi-auto-vm \
  --memory 2048 \
  --cores 2 \
  --cpu host \
  --net0 virtio,bridge=vmbr1 \
  --scsihw virtio-scsi-single \
  --serial0 socket \
  --vga serial0

qm disk import "$VMID" "$IMAGE" sdi-rbd

DISK="$(qm config "$VMID" |
  awk '$1=="unused0:" {print $2; exit}')"

[[ -n "$DISK" ]] || {
  echo "Imported disk not attached. Inspect VM 9111."
  exit 1
}

qm set "$VMID" \
  --scsi0 "$DISK" \
  --ide2 sdi-rbd:cloudinit \
  --boot order=scsi0 \
  --ciuser debian \
  --sshkeys /root/sdi-auto-vm.pub \
  --ipconfig0 ip=10.77.0.21/24,gw=10.77.0.1 \
  --nameserver 8.8.8.8

qm cloudinit update "$VMID"
qm start "$VMID"

echo "=== DEPLOYMENT RESULTS ==="

pct status "$CTID"
qm status "$VMID"

echo "=== LXC NETWORK TEST ==="
pct exec "$CTID" -- ip -4 -br addr
pct exec "$CTID" -- ping -c 2 -W 2 1.1.1.1

echo "VM boot may still be in progress."
REMOTE
