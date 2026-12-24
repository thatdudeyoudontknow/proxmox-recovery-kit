#!/usr/bin/env bash
set -euo pipefail

echo "=== ARM AUTOMATIC ROLLBACK ==="

ssh root@192.168.50.11 'bash -s' <<'REMOTE'
set -euo pipefail

test "$(hostname -s)" = "pve1"

CONFIG=/etc/pve/firewall/cluster.fw
BACKUP=/root/sdi-wordpress-firewall-backup.fw
ROLLBACK=/root/sdi-wordpress-firewall-rollback.sh

# Confirm exactly the expected staged configuration.
expected="$(printf '[OPTIONS]\nenable: 0\npolicy_in: ACCEPT\npolicy_out: ACCEPT')"
test "$(cat "$CONFIG")" = "$expected"

# Refuse to overwrite an existing rollback.
test ! -e "$BACKUP"
test ! -e "$ROLLBACK"
test ! -e /run/systemd/transient/sdi-wp-fw-rollback.timer

for id in 9201 9202 9203 9204; do
  test -s "/etc/pve/firewall/${id}.fw"
  grep -Fxq 'enable: 1' "/etc/pve/firewall/${id}.fw"
  grep -Fxq 'policy_in: DROP' "/etc/pve/firewall/${id}.fw"
done

cp "$CONFIG" "$BACKUP"

cat > "$ROLLBACK" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cp /root/sdi-wordpress-firewall-backup.fw \
   /etc/pve/firewall/cluster.fw
logger -t sdi-firewall "Automatic firewall rollback executed"
EOF

chmod 700 "$ROLLBACK"

systemd-run \
  --unit=sdi-wp-fw-rollback \
  --on-active=5m \
  /usr/bin/bash "$ROLLBACK"

systemctl is-active --quiet sdi-wp-fw-rollback.timer

echo "=== ENABLE DATACENTER FIREWALL ==="

cat > "$CONFIG" <<'EOF'
[OPTIONS]
enable: 1
policy_in: ACCEPT
policy_out: ACCEPT
EOF

echo "FIREWALL ENABLED — ROLLBACK ARMED"
REMOTE

echo "=== VERIFY ALL THREE HOSTS ==="

for ip in 192.168.50.11 192.168.50.12 192.168.50.13; do
  echo "--- $ip ---"

  success=0

  for attempt in $(seq 1 12); do
    if ssh -o ConnectTimeout=5 root@"$ip" \
      "pve-firewall status | grep -Fq 'Status: enabled/running'"; then
      success=1
      break
    fi
    sleep 2
  done

  test "$success" -eq 1

  ssh root@"$ip" '
    hostname -s
    pve-firewall status
    pvecm status | grep "^Quorate:"
  '
done

echo "=== VERIFY ALL FOUR WORDPRESS SITES ==="

for entry in \
  "192.168.50.11 9201 10.77.0.31" \
  "192.168.50.12 9202 10.77.0.32" \
  "192.168.50.13 9203 10.77.0.33" \
  "192.168.50.11 9204 10.77.0.34"
do
  read -r host id guest_ip <<< "$entry"

  ssh root@"$host" bash -s -- "$id" "$guest_ip" <<'REMOTE'
set -euo pipefail

id="$1"
ip="$2"

pct status "$id" | grep -Fxq 'status: running'

pct exec "$id" -- systemctl is-active --quiet apache2
pct exec "$id" -- systemctl is-active --quiet mariadb

curl --fail --silent --show-error \
  --max-time 10 \
  --output /dev/null \
  "http://${ip}/"

pct exec "$id" -- ping -c 1 -W 2 1.1.1.1 >/dev/null

echo "WORDPRESS NETWORK PASS: $id ($ip)"
REMOTE

done

echo "=== DISARM ROLLBACK ==="

ssh root@192.168.50.11 '
set -e

systemctl is-active --quiet sdi-wp-fw-rollback.timer

systemctl stop sdi-wp-fw-rollback.timer

echo "ROLLBACK DISARMED"
pve-firewall status
'

echo "=== FIREWALL ACTIVATION PASS ==="
