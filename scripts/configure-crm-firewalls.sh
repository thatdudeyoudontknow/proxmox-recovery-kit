#!/usr/bin/env bash
set -euo pipefail

KEY="$HOME/.ssh/sdi_crm_admin"
test -s "$KEY"

echo "=== PREFLIGHT ==="

ssh root@192.168.50.11 '
  set -e
  grep -Fxq "enable: 1" /etc/pve/firewall/cluster.fw
  grep -Fxq "policy_in: ACCEPT" /etc/pve/firewall/cluster.fw
  for id in 9301 9302 9303; do
    test ! -e "/etc/pve/firewall/${id}.fw"
  done
'

for spec in \
  "192.168.50.11 9301 10.77.0.41 sdi-crm1" \
  "192.168.50.12 9302 10.77.0.42 sdi-crm2" \
  "192.168.50.13 9303 10.77.0.43 sdi-crm3"
do
  read -r host id ip name <<< "$spec"

  ssh root@"$host" bash -s -- "$id" "$name" <<'REMOTE'
set -euo pipefail
id="$1"
name="$2"

pve-firewall status | grep -Fq 'enabled/running'
test "$(qm status "$id")" = "status: running"
qm config "$id" | grep -Fxq "name: $name"
qm config "$id" | grep '^net0:' |
  grep -q 'bridge=vmbr1,firewall=1'
REMOTE

  ssh \
    -i "$KEY" \
    -o IdentitiesOnly=yes \
    -o BatchMode=yes \
    -o StrictHostKeyChecking=yes \
    -J root@"$host" \
    crmops@"$ip" 'test "$(sudo -n id -u)" = 0'

  echo "PREFLIGHT PASS: $id"
done

rollback_needed=1

rollback() {
  if [[ "$rollback_needed" == 1 ]]; then
    echo "=== ROLLING BACK NEW CRM FIREWALL POLICIES ==="
    ssh root@192.168.50.11 '
      rm -f /etc/pve/firewall/9301.fw \
            /etc/pve/firewall/9302.fw \
            /etc/pve/firewall/9303.fw
    ' || echo "WARNING: Automatic rollback failed"
  fi
}

trap rollback EXIT

echo "=== APPLY CRM FIREWALLS ==="

ssh root@192.168.50.11 'bash -s' <<'REMOTE'
set -euo pipefail

for id in 9301 9302 9303; do
  test ! -e "/etc/pve/firewall/${id}.fw"
done

for id in 9301 9302 9303; do
  cat > "/etc/pve/firewall/${id}.fw" <<'FW'
[OPTIONS]
enable: 1
policy_in: DROP
policy_out: ACCEPT

[RULES]
IN ACCEPT -p tcp -dport 22 -source 10.77.0.1
IN ACCEPT -p tcp -dport 80
FW
done

echo "CRM FIREWALL POLICIES WRITTEN"
REMOTE

sleep 6

echo "=== VERIFY FIREWALL CONNECTIVITY ==="

for spec in \
  "192.168.50.11 9301 10.77.0.41" \
  "192.168.50.12 9302 10.77.0.42" \
  "192.168.50.13 9303 10.77.0.43"
do
  read -r host id ip <<< "$spec"

  ssh root@"$host" bash -s -- "$ip" <<'REMOTE'
set -euo pipefail
pve-firewall status | grep -Fq 'enabled/running'
curl -4 -fsS --max-time 15 \
  -o /dev/null "http://$1/"
REMOTE

  ssh \
    -i "$KEY" \
    -o IdentitiesOnly=yes \
    -o BatchMode=yes \
    -o StrictHostKeyChecking=yes \
    -J root@"$host" \
    crmops@"$ip" '
      test "$(sudo -n id -u)" = 0
    '

  echo "CRM FIREWALL CONNECTIVITY PASS: $id"
done

rollback_needed=0
echo "=== ALL CRM FIREWALL CONNECTIVITY TESTS PASSED ==="
