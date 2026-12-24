#!/usr/bin/env bash
set -euo pipefail

KEEP=7
node="$(hostname -s)"

case "$node" in
  pve1|pve2|pve3) ;;
  *) echo "Unexpected node: $node" >&2; exit 1 ;;
esac

# Share the existing snapshot lock to avoid concurrent operations.
exec 9>/run/lock/sdi-crm-snapshots.lock

flock -n 9 || {
  echo "Snapshot operation already running"
  exit 1
}

pvecm status | grep -Eq '^Quorate:[[:space:]]+Yes'

echo "=== CRM RETENTION DRY RUN: $node ==="

for id in 9301 9302 9303; do
  config="/etc/pve/nodes/${node}/qemu-server/${id}.conf"

  # Only inspect VMs currently owned by this node.
  if [[ ! -f "$config" ]]; then
    continue
  fi

  case "$id" in
    9301) name=sdi-crm1 ;;
    9302) name=sdi-crm2 ;;
    9303) name=sdi-crm3 ;;
  esac

  qm config "$id" | grep -Fxq "name: $name"
  qm config "$id" | grep -Eq '^scsi0: sdi-rbd:'

  json="$(
    pvesh get "/nodes/$node/qemu/$id/snapshot" \
      --output-format json
  )"

  jq -e 'type == "array"' <<< "$json" >/dev/null

  names="$(
    jq -r '
      [
        .[]
        | .name?
        | select(
            type == "string" and
            test("^sdi_daily_[0-9]{4}-[0-9]{2}-[0-9]{2}$")
          )
      ]
      | unique
      | sort
      | reverse
      | .[]
    ' <<< "$json"
  )"

  echo "=== VM $id ==="

  if [[ -z "$names" ]]; then
    echo "No managed daily snapshots"
    continue
  fi

  index=0

  while IFS= read -r snapshot; do
    ((index+=1))

    if (( index <= KEEP )); then
      echo "KEEP: $snapshot"
    else
      echo "WOULD DELETE: $snapshot"
    fi
  done <<< "$names"

done

echo "RETENTION DRY RUN PASS: $node"
echo "NO SNAPSHOTS WERE DELETED"
