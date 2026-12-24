#!/usr/bin/env bash
set -euo pipefail

KNOWN_HOSTS="$(mktemp)"
trap 'rm -f "$KNOWN_HOSTS"' EXIT

for role in ops audit; do
  test -s "$HOME/.ssh/sdi_wp_${role}"
done

for entry in \
  "192.168.50.11 9201 1 10.77.0.31" \
  "192.168.50.12 9202 2 10.77.0.32" \
  "192.168.50.13 9203 3 10.77.0.33" \
  "192.168.50.11 9204 4 10.77.0.34"
do
  read -r host id site ip <<< "$entry"

  echo "========== CONTAINER $id =========="

  echo "=== PIN SSH HOST KEY ==="

  key="$(ssh root@"$host" \
    "pct exec $id -- cat /etc/ssh/ssh_host_ed25519_key.pub")"

  [[ "$key" == ssh-ed25519\ * ]]
  printf '%s %s\n' "$ip" "$key" >> "$KNOWN_HOSTS"

  echo "=== TEST BOTH SSH USERS ==="

  for role in ops audit; do
    user="wp${site}${role}"

    result="$(ssh \
      -i "$HOME/.ssh/sdi_wp_${role}" \
      -o IdentitiesOnly=yes \
      -o BatchMode=yes \
      -o PasswordAuthentication=no \
      -o StrictHostKeyChecking=yes \
      -o UserKnownHostsFile="$KNOWN_HOSTS" \
      -o ConnectTimeout=7 \
      -J "root@$host" \
      "${user}@${ip}" \
      'id -un')"

    test "$result" = "$user"
    echo "SSH PASS: $user"
  done

  echo "=== TEST FIREWALL DROP RULE ==="

  ssh root@"$host" bash -s -- "$id" "$ip" <<'REMOTE'
set -euo pipefail

id="$1"
ip="$2"

test "$(grep '^enable:' /etc/pve/firewall/cluster.fw)" = "enable: 1"
pve-firewall status | grep -Fq 'enabled/running'

pct exec "$id" -- test ! -e /run/sdi-fwtest.pid

pct exec "$id" -- bash -c '
  if ss -lnt | grep -q ":8080 "; then
    echo "Port 8080 already occupied"
    exit 1
  fi
'

cleanup() {
  pct exec "$id" -- bash -c '
    if test -f /run/sdi-fwtest.pid; then
      kill "$(cat /run/sdi-fwtest.pid)" 2>/dev/null || true
      rm -f /run/sdi-fwtest.pid
    fi
  ' || true
}
trap cleanup EXIT

pct exec "$id" -- bash -c '
  php -S 0.0.0.0:8080 -t /var/www/html \
    >/tmp/sdi-fwtest.log 2>&1 </dev/null &
  echo $! >/run/sdi-fwtest.pid
'

sleep 2

# Confirm that the service really is listening.
pct exec "$id" -- curl -4 -sS \
  --max-time 5 -o /dev/null http://127.0.0.1:8080/

echo "TEST SERVICE LISTENING: $id"

# The Proxmox host should be blocked from TCP/8080.
set +e
curl -4 -s --connect-timeout 3 --max-time 4 \
  -o /dev/null "http://${ip}:8080/"
result=$?
set -e

if test "$result" -ne 28; then
  echo "BLOCK TEST FAILED: curl exit code $result"
  exit 1
fi

# HTTP/80 must remain accessible.
curl -4 -fsS --max-time 5 \
  -o /dev/null "http://${ip}/"

echo "FIREWALL PASS: HTTP allowed, TCP/8080 blocked"
REMOTE

done

echo "=== ALL WORDPRESS SECURITY TESTS PASSED ==="
