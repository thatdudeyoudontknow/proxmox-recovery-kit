#!/usr/bin/env bash
set -euo pipefail

echo "=== PREFLIGHT: ALL THREE NODES ==="

for entry in \
  "192.168.50.11 pve1" \
  "192.168.50.12 pve2" \
  "192.168.50.13 pve3"
do
  read -r host node <<< "$entry"

  ssh -o ConnectTimeout=8 root@"$host" bash -s -- "$node" <<'REMOTE'
set -euo pipefail

test "$(hostname -s)" = "$1"

grep -Fxq 'enable: 0' /etc/pve/firewall/cluster.fw

iptables -t raw -C PREROUTING \
  -i 'fwbr+' -j CT --zone 1

iptables -t nat -C POSTROUTING \
  -s 10.77.0.0/24 -o vmbr0 -j MASQUERADE

pvecm status | grep -Eq '^Quorate:[[:space:]]+Yes'

echo "PREFLIGHT PASS: $1"
REMOTE
done

echo "=== ARM ROLLBACK AND ENABLE FIREWALL ==="

ssh root@192.168.50.11 'bash -s' <<'REMOTE'
set -euo pipefail

test "$(hostname -s)" = "pve1"

CONFIG=/etc/pve/firewall/cluster.fw
BACKUP=/root/sdi-wp-fw-v2-backup.fw
ROLLBACK=/root/sdi-wp-fw-v2-rollback.sh
UNIT=sdi-wp-fw-rollback-v2

test ! -e "$BACKUP"
test ! -e "$ROLLBACK"
test ! -e "/run/systemd/transient/${UNIT}.timer"

expected="$(printf '[OPTIONS]\nenable: 0\npolicy_in: ACCEPT\npolicy_out: ACCEPT')"
test "$(cat "$CONFIG")" = "$expected"

for id in 9201 9202 9203 9204; do
  test -s "/etc/pve/firewall/${id}.fw"
  grep -Fxq 'enable: 1' "/etc/pve/firewall/${id}.fw"
  grep -Fxq 'policy_in: DROP' "/etc/pve/firewall/${id}.fw"
done

cp "$CONFIG" "$BACKUP"

cat > "$ROLLBACK" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cp /root/sdi-wp-fw-v2-backup.fw /etc/pve/firewall/cluster.fw
logger -t sdi-firewall "WordPress firewall v2 rollback executed"
EOF

chmod 700 "$ROLLBACK"

systemd-run \
  --unit="$UNIT" \
  --on-active=12m \
  /usr/bin/bash "$ROLLBACK"

systemctl is-active --quiet "${UNIT}.timer"

sed -i 's/^enable: 0$/enable: 1/' "$CONFIG"

grep -Fxq 'enable: 1' "$CONFIG"

echo "FIREWALL ENABLED — ROLLBACK ARMED"
REMOTE

echo "=== VERIFY PROXMOX AND WORDPRESS ==="

for entry in \
  "192.168.50.11 9201 10.77.0.31" \
  "192.168.50.12 9202 10.77.0.32" \
  "192.168.50.13 9203 10.77.0.33" \
  "192.168.50.11 9204 10.77.0.34"
do
  read -r host id guest_ip <<< "$entry"

  ssh -o ConnectTimeout=8 root@"$host" bash -s -- \
    "$id" "$guest_ip" <<'REMOTE'
set -euo pipefail

id="$1"
ip="$2"

pve-firewall status | grep -Fq 'Status: enabled/running'

iptables -t raw -C PREROUTING \
  -i 'fwbr+' -j CT --zone 1

pct status "$id" | grep -Fxq 'status: running'

curl -4 -fsS --max-time 10 \
  -o /dev/null "http://${ip}/"

pct exec "$id" -- ping -c 1 -W 3 1.1.1.1 >/dev/null
pct exec "$id" -- getent ahostsv4 deb.debian.org >/dev/null

pct exec "$id" -- curl -4 -fsSI \
  --max-time 15 https://deb.debian.org/ >/dev/null

echo "FIREWALL CONNECTIVITY PASS: $id"
REMOTE
done

echo "=== CONFIRM CLUSTER ==="

ssh root@192.168.50.11 '
  set -e
  pvecm status | grep -Eq "^Quorate:[[:space:]]+Yes"
  ceph health
'

echo "=== DISARM ROLLBACK ==="

ssh root@192.168.50.11 '
  set -e
  grep -Fxq "enable: 1" /etc/pve/firewall/cluster.fw
  systemctl is-active --quiet sdi-wp-fw-rollback-v2.timer
  systemctl stop sdi-wp-fw-rollback-v2.timer
  echo "ROLLBACK DISARMED"
'

echo "=== FIREWALL CONNECTIVITY VERIFICATION PASS ==="
