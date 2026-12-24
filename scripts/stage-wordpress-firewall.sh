#!/usr/bin/env bash
set -euo pipefail

ssh root@192.168.50.11 'bash -s' <<'REMOTE'
set -euo pipefail

echo "=== SAFETY CHECK ==="

test "$(hostname -s)" = "pve1"

pvecm status | awk '
  /^Quorate:/ && $2=="Yes" {ok=1}
  END {exit !ok}
'

pve-firewall status | grep -Fq 'disabled/running'

# Do not overwrite existing configurations.
test ! -e /etc/pve/firewall/cluster.fw

for id in 9201 9202 9203 9204; do
  test ! -e "/etc/pve/firewall/${id}.fw"
done

echo "=== STAGING GUEST FIREWALL RULES ==="

for id in 9201 9202 9203 9204; do
  cat > "/etc/pve/firewall/${id}.fw" <<'FW'
[OPTIONS]
enable: 1
policy_in: DROP
policy_out: ACCEPT

[RULES]
IN ACCEPT -p tcp -dport 22 -source 10.77.0.1
IN ACCEPT -p tcp -dport 80
FW

  echo "Staged firewall for $id"
done

echo "=== STAGING DATACENTER SETTINGS ==="

cat > /etc/pve/firewall/cluster.fw <<'FW'
[OPTIONS]
enable: 0
policy_in: ACCEPT
policy_out: ACCEPT
FW

echo "=== VALIDATING CONFIGURATION ==="

pve-firewall status

echo "=== CONFIGURATION ==="
cat /etc/pve/firewall/cluster.fw
cat /etc/pve/firewall/9201.fw

echo "FIREWALL STAGING COMPLETE — NOT ACTIVATED"
REMOTE
