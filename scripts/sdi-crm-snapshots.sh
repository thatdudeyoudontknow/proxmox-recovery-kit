#!/usr/bin/env bash
set -euo pipefail

node="$(hostname -s)"

case "$node" in
  pve1|pve2|pve3) ;;
  *) echo "Unexpected node: $node" >&2; exit 1 ;;
esac

exec 9>/run/lock/sdi-crm-snapshots.lock
flock -n 9 || {
  echo "Snapshot job already running"
  exit 1
}

pvecm status |
  grep -Eq '^Quorate:[[:space:]]+Yes'

# Scheduled runs begin at 02:00. --force permits a manual test.
hour="$(date +%H)"
if [[ "${1:-}" != "--force" ]] && (( 10#$hour < 2 )); then
  echo "Before 02:00 — skipping"
  exit 0
fi

today="$(date +%Y-%m-%d)"
snap="sdi_daily_${today}"

for id in 9301 9302 9303; do
  case "$id" in
    9301) name=sdi-crm1 ;;
    9302) name=sdi-crm2 ;;
    9303) name=sdi-crm3 ;;
  esac

  config="/etc/pve/nodes/${node}/qemu-server/${id}.conf"

  # Only act on VMs currently assigned to this node.
  if [[ ! -f "$config" ]]; then
    echo "SKIP $id: not on $node"
    continue
  fi

  qm config "$id" | grep -Fxq "name: $name"
  qm config "$id" | grep -Eq '^scsi0: sdi-rbd:'

  snapshots="$(
    pvesh get "/nodes/$node/qemu/$id/snapshot" \
      --output-format json
  )"

  jq -e 'type == "array"' <<< "$snapshots" >/dev/null

  if jq -e --arg snap "$snap" \
    'any(.[]; .name == $snap)' \
    <<< "$snapshots" >/dev/null; then
    echo "SKIP $id: snapshot already exists"
    continue
  fi

  echo "CREATING $id: $snap"

  qm snapshot "$id" "$snap" \
    --vmstate 0 \
    --description "Automated SDI CRM daily disk snapshot"

  pvesh get "/nodes/$node/qemu/$id/snapshot" \
    --output-format json |
    jq -e --arg snap "$snap" \
      'any(.[]; .name == $snap)' >/dev/null

  echo "SNAPSHOT PASS: $id $snap"
done

echo "CRM SNAPSHOT JOB COMPLETE: $node"
