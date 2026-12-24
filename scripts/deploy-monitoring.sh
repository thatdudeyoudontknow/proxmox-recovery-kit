#!/usr/bin/env bash
set -euo pipefail

ssh root@192.168.50.11 'bash -s' <<'REMOTE'
set -euo pipefail

ID=9400
IP=10.77.0.50
TEMPLATE=debian-13-standard_13.6-1_amd64.tar.zst

echo "=== SAFETY CHECK ==="

test "$(hostname -s)" = "pve1"
test "$(ceph health)" = "HEALTH_OK"
ip -4 addr show vmbr1 | grep -Fq '10.77.0.1/24'

# Correctly distinguish available and occupied VMIDs.
vmid_exists="$(
  pvesh get /cluster/resources --type vm --output-format json |
    jq -r --argjson id "$ID" \
      'any(.[]; .vmid == $id)'
)"

if [[ "$vmid_exists" != "false" ]]; then
  echo "VMID $ID unavailable"
  exit 1
fi

echo "VMID $ID AVAILABLE"

test -s "/var/lib/vz/template/cache/$TEMPLATE"

if grep -REq '10\.77\.0\.50/' \
  /etc/pve/nodes 2>/dev/null; then
  echo "IP already assigned"
  exit 1
fi

if ping -c 1 -W 1 "$IP" >/dev/null 2>&1; then
  echo "IP already responding"
  exit 1
fi

echo "=== CREATE MONITORING LXC ==="

pct create "$ID" "local:vztmpl/$TEMPLATE" \
  --hostname sdi-monitor \
  --cores 2 \
  --memory 1024 \
  --swap 512 \
  --rootfs sdi-rbd:8 \
  --unprivileged 1 \
  --features nesting=1 \
  --net0 "name=eth0,bridge=vmbr1,ip=${IP}/24,gw=10.77.0.1,type=veth,firewall=1" \
  --nameserver 8.8.8.8 \
  --onboot 1

pct start "$ID"

echo "=== INSTALL PROMETHEUS ==="

pct exec "$ID" -- apt-get update -qq

pct exec "$ID" -- env DEBIAN_FRONTEND=noninteractive \
  apt-get install -y prometheus curl

pct exec "$ID" -- systemctl enable --now prometheus

echo "=== VERIFY PROMETHEUS ==="

pct exec "$ID" -- systemctl is-active prometheus

for i in $(seq 1 12); do
  if curl -fsS --max-time 5 \
      "http://${IP}:9090/-/ready"; then
    echo
    echo "PROMETHEUS READY"
    exit 0
  fi

  sleep 5
done

echo "Prometheus did not become ready"
exit 1
REMOTE
