#!/usr/bin/env bash
# Gate 03 v0.1: inspection only; deliberately contains no partition-write path.
set -euo pipefail
exec python3 - "$@" <<'PY'
import argparse
import json
import os
import re
import socket
import subprocess
import sys

BIOS = '21686148-6449-6e6f-744e-656564454649'
EFI = 'c12a7328-f81f-11d2-ba4b-00a0c93ec93b'
LVM = 'e6d6d379-f507-44c2-a23c-238f2a3df928'
LINUX = '0fc63daf-8483-4772-8e79-3d69d8477de4'
PART_LABEL = 'SDI_CEPH_OSD'


def fail(message):
    raise ValueError(message)


def run(*args):
    proc = subprocess.run(args, text=True, capture_output=True, check=False)
    if proc.returncode != 0:
        fail(f"{' '.join(args)} exited {proc.returncode}: {proc.stderr.strip()}")
    return proc.stdout


def check_table(table, disk, size_gib):
    p = table.get('partitiontable')
    if not isinstance(p, dict) or p.get('label', '').lower() != 'gpt':
        fail('Only a valid GPT partition table is accepted')
    if p.get('device') != disk or p.get('unit') != 'sectors':
        fail('Unexpected GPT target device or unit')
    guid = str(p.get('id', '')).upper()
    if not re.fullmatch(r'[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}', guid):
        fail('Missing or invalid GPT disk GUID')
    sector = p.get('sectorsize')
    if not isinstance(sector, int) or sector not in (512, 4096):
        fail('Unsupported logical sector size')
    first, last = p.get('firstlba'), p.get('lastlba')
    if not isinstance(first, int) or not isinstance(last, int) or first < 0 or last <= first:
        fail('Invalid GPT usable sector bounds')
    parts = p.get('partitions')
    if not isinstance(parts, list) or len(parts) not in (3, 4):
        fail('Expected exactly three protected PVE partitions, plus optional OSD')
    parts = sorted(parts, key=lambda v: v.get('start', -1))
    expected_types = (BIOS, EFI, LVM)
    bounds = []
    for idx, entry in enumerate(parts):
        start, size = entry.get('start'), entry.get('size')
        if not isinstance(start, int) or not isinstance(size, int) or size < 1:
            fail('Invalid GPT partition extent')
        end = start + size - 1
        if start < first or end > last or (bounds and start <= bounds[-1][1]):
            fail('Partition outside usable GPT space or overlapping')
        bounds.append((start, end))
        if idx < 3:
            if entry.get('node') != f'{disk}{idx + 1}' or str(entry.get('type', '')).lower() != expected_types[idx]:
                fail(f'Unexpected protected PVE partition {idx + 1}: node/type')
            if not entry.get('uuid'):
                fail('Protected partition has no PARTUUID')
    # A guarded school-lab assumption, not a claim about arbitrary installations.
    if parts[0]['start'] != 34 or parts[0]['size'] != 2014:
        fail('Unexpected BIOS partition geometry; manual review required')
    if parts[1]['start'] != 2048 or parts[1]['size'] != 2097152:
        fail('Unexpected EFI partition geometry; manual review required')
    os_end = bounds[2][1]
    if bounds[2][0] != 2099200 or os_end > (120 * 2**30 // sector):
        fail('Unexpected OS LVM geometry or oversized OS allocation')
    alignment = max(1, 1048576 // sector)
    start = ((os_end + 1 + alignment - 1) // alignment) * alignment
    sectors_per_gib = 2**30 // sector
    length = size_gib * sectors_per_gib
    end = start + length - 1
    if end > last:
        fail(f'Insufficient contiguous trailing GPT space for {size_gib} GiB')
    if len(parts) == 4:
        osd = parts[3]
        if (osd.get('node') != f'{disk}4' or osd.get('start') != start
            or osd.get('size') != length or osd.get('name') != PART_LABEL
            or str(osd.get('type', '')).lower() != LINUX or not osd.get('uuid')):
            fail('Existing fourth partition conflicts with intended unformatted OSD')
        status = 'ALREADY_EXISTS_UNFORMATTED_CANDIDATE'
    else:
        status = 'PLAN_ONLY_NO_PARTITION_CREATED'
    return {
        'status': status, 'disk': disk, 'disk_guid': guid, 'logical_sector_bytes': sector,
        'os_partition': f'{disk}3', 'os_end_sector': os_end,
        'proposed_partition': f'{disk}4', 'partition_label': PART_LABEL,
        'start_sector': start, 'end_sector_inclusive': end, 'size_gib': size_gib,
        'available_trailing_gib': round((last - os_end) * sector / 2**30, 3),
        'remaining_after_plan_gib': round((last - end) * sector / 2**30, 3),
        'alignment_sectors': alignment,
    }


def inspect_live(disk, expected_node):
    if os.geteuid() != 0:
        fail('Live inspection requires root (sfdisk block-device read access)')
    hostname = socket.gethostname().split('.')[0]
    if hostname != expected_node:
        fail(f'Host mismatch: expected {expected_node}, actual {hostname}')
    if disk != '/dev/sda' or not os.path.exists(disk) or not os.path.exists('/sys/class/block/sda'):
        fail('Unexpected or absent target disk; this release supports only /dev/sda')
    if run('lsblk', '-dnro', 'TYPE', disk).strip() != 'disk':
        fail('Target is not a parent disk')
    sector = int(run('blockdev', '--getss', disk).strip())
    sectors = int(run('blockdev', '--getsz', disk).strip())
    table = json.loads(run('sfdisk', '--json', disk))
    p = table['partitiontable']
    if p.get('sectorsize') != sector or p.get('lastlba', 0) >= sectors:
        fail('GPT and kernel geometry disagree')
    # Validation of installed OS device signatures. Never write during inspection.
    if run('lsblk', '-dnro', 'FSTYPE', disk + '2').strip() != 'vfat':
        fail('ESP FAT signature not found on /dev/sda2')
    if run('lsblk', '-dnro', 'FSTYPE', disk + '3').strip() != 'LVM2_member':
        fail('PVE LVM signature not found on /dev/sda3')
    pvs = run('pvs', '--noheadings', '-o', 'pv_name')
    if disk + '3' not in pvs.split():
        fail('PVE LVM physical volume ownership is not recognized')
    root = run('findmnt', '-nro', 'SOURCE', '/').strip()
    if not root.startswith('/dev/mapper/pve-'):
        fail('Root filesystem is not on the expected pve LVM volume')
    # Parted is only used in inspection mode and must agree that the table is GPT.
    parted = run('parted', '-s', disk, 'unit', 's', 'print', 'free')
    if 'Partition Table: gpt' not in parted:
        fail('parted does not recognize GPT')
    return table


def main():
    parser = argparse.ArgumentParser(description='Gate 03 read-only Proxmox OSD partition planner')
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument('--check', action='store_true', help='read-only planning')
    group.add_argument('--apply', action='store_true', help='UNIMPLEMENTED; always refused in v0.1')
    parser.add_argument('--node', required=True, choices=('pve1', 'pve2', 'pve3'))
    parser.add_argument('--disk', default='/dev/sda')
    parser.add_argument('--size-gib', required=True, type=int)
    parser.add_argument('--fixture', help='local unit-testing fixture; never live evidence')
    args = parser.parse_args()
    if args.apply:
        fail('REFUSED: --apply is deliberately disabled in Gate 03 v0.1')
    if not (16 <= args.size_gib <= 400):
        fail('Requested OSD partition must be between 16 and 400 GiB')
    if args.fixture:
        with open(args.fixture, encoding='utf-8') as fh:
            table = json.load(fh)
        origin = 'LOCAL_TEST_FIXTURE_NOT_LIVE_EVIDENCE'
    else:
        table = inspect_live(args.disk, args.node)
        origin = 'LIVE_READ_ONLY_INSPECTION'
    plan = check_table(table, args.disk, args.size_gib)
    if not args.fixture and plan['status'] == 'ALREADY_EXISTS_UNFORMATTED_CANDIDATE':
        # Signatures or mountpoints make it unsuitable as a clean new OSD.
        if run('wipefs', '-n', plan['proposed_partition']).strip():
            fail('Existing fourth partition has signatures; manual review required')
        if run('lsblk', '-dnro', 'MOUNTPOINTS', plan['proposed_partition']).strip():
            fail('Existing fourth partition is mounted; manual review required')
    print(json.dumps({'source': origin, 'node': args.node, **plan}, indent=2, sort_keys=True))
    print('SAFETY: no GPT changes, filesystem formatting or OSD provisioning performed.')


try:
    main()
except (ValueError, OSError, json.JSONDecodeError) as exc:
    print(f'BLOCKED: {exc}', file=sys.stderr)
    sys.exit(2)
PY
