#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

KEY="$HOME/.ssh/id_ed25519.pub"
test -s "$KEY" || { echo "SSH public key missing"; exit 1; }

echo "=== VERIFY GUEST BRIDGES ==="

for ip in 192.168.50.11 192.168.50.12 192.168.50.13; do
  ssh -o StrictHostKeyChecking=yes root@"$ip" \
    "ip -4 addr show vmbr1 | grep -Fq '10.77.0.1/24'"
  echo "$ip: READY"
done

scp -q -o StrictHostKeyChecking=yes \
  "$KEY" root@192.168.50.11:/root/sdi-crm-key.pub

echo "=== CREATE CRM VMS ==="

ssh -o StrictHostKeyChecking=yes root@192.168.50.11 'bash -s' <<'REMOTE'
set -euo pipefail

IMAGE=/var/lib/vz/template/debian-13-genericcloud-amd64.qcow2

test "$(hostname -s)" = "pve1"
test -s "$IMAGE"
test -s /root/sdi-crm-key.pub
pvecm status | grep -Eq '^Quorate:[[:space:]]+Yes'
test "$(ceph health)" = HEALTH_OK

pvesm status | awk '
  $1=="sdi-rbd" && $3=="active" {found=1}
  END {exit !found}
'

echo "=== CHECK CLUSTER-WIDE VMIDS ==="

resources="$(pvesh get /cluster/resources \
  --type vm --output-format json)"

for id in 9301 9302 9303; do
  if jq -e --argjson id "$id" \
    'any(.[]; .vmid == $id)' <<< "$resources" >/dev/null; then
    echo "VMID $id already exists. Refusing to overwrite."
    exit 1
  fi
done

for spec in \
  "9301 sdi-crm1 10.77.0.41" \
  "9302 sdi-crm2 10.77.0.42" \
  "9303 sdi-crm3 10.77.0.43"
do
  read -r id name ip <<< "$spec"

  echo "=== CREATE $name ==="

  qm create "$id" \
    --name "$name" \
    --cores 2 \
    --memory 2048 \
    --cpu host \
    --scsihw virtio-scsi-single \
    --net0 virtio,bridge=vmbr1,firewall=1 \
    --serial0 socket \
    --vga serial0

  qm disk import "$id" "$IMAGE" sdi-rbd

  disk="$(qm config "$id" |
    awk '$1=="unused0:" {print $2; exit}')"

  test -n "$disk"

  qm set "$id" \
    --scsi0 "$disk" \
    --ide2 sdi-rbd:cloudinit \
    --boot order=scsi0 \
    --ciuser debian \
    --sshkeys /root/sdi-crm-key.pub \
    --ipconfig0 "ip=${ip}/24,gw=10.77.0.1" \
    --nameserver 8.8.8.8

  qm disk resize "$id" scsi0 50G
  qm cloudinit update "$id"

  echo "CREATED: $name ($id)"
done

echo "=== DISTRIBUTE ACROSS CLUSTER ==="

qm migrate 9302 pve2
qm migrate 9303 pve3

echo "CRM VM CREATION AND DISTRIBUTION COMPLETE"
REMOTE

echo "=== START ALL THREE VMS ==="

for spec in \
  "192.168.50.11 9301" \
  "192.168.50.12 9302" \
  "192.168.50.13 9303"
do
  read -r host id <<< "$spec"

  ssh -o StrictHostKeyChecking=yes root@"$host" \
    "test \"\$(qm status $id)\" = 'status: stopped' &&
     qm start $id &&
     qm status $id &&
     qm config $id | grep -E '^(name|cores|memory|scsi0|net0|ipconfig0):'"
done

echo "=== CRM VM DEPLOYMENT COMPLETE ==="
