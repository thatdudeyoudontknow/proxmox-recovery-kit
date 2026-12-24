#!/usr/bin/env bash
# Read-only inspector. Do not automatically create OSD partitions.
set -euo pipefail
DISK="${1:-/dev/sda}"
[[ -b "$DISK" ]] || { echo "Geen block device: $DISK"; exit 1; }
echo '== SELECTED DISK =='
lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS "$DISK"
echo '== FREE SPACE (GB) =='
parted -s "$DISK" unit GB print free
echo
printf '%s\n' 'Maak OSD-partitie pas nadat je de bovenste vrije START/END hebt gecontroleerd.'
printf '%s\n' 'Bewaar de apparaatnaam van de NIEUWE partition: /dev/sda4 is slechts een voorbeeld.'
printf '%s\n' 'Voor PVE Ceph OSD: check pveceph osd create --help en pveceph status vóór uitvoer.'
