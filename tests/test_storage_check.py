import json
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / 'scripts' / 'create-osd-partition.sh'
BIOS = '21686148-6449-6E6F-744E-656564454649'
EFI = 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B'
LVM = 'E6D6D379-F507-44C2-A23C-238F2A3DF928'
LINUX = '0FC63DAF-8483-4772-8E79-3D69D8477DE4'


def fixture():
    return {'partitiontable': {
        'label': 'gpt', 'id': '661996F4-449F-4B76-A411-DA026046FC79',
        'device': '/dev/sda', 'unit': 'sectors', 'firstlba': 34,
        'lastlba': 1048575966, 'sectorsize': 512,
        'partitions': [
            {'node': '/dev/sda1', 'start': 34, 'size': 2014, 'type': BIOS, 'uuid': 'bios-id'},
            {'node': '/dev/sda2', 'start': 2048, 'size': 2097152, 'type': EFI, 'uuid': 'efi-id'},
            {'node': '/dev/sda3', 'start': 2099200, 'size': 207616001, 'type': LVM, 'uuid': 'lvm-id'},
        ]}}


class StorageCheckTests(unittest.TestCase):
    def check(self, obj, *extra):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'fixture.json'
            path.write_text(json.dumps(obj))
            return subprocess.run(['bash', str(SCRIPT), '--check', '--node', 'pve1',
                                   '--disk', '/dev/sda', '--size-gib', '380',
                                   '--fixture', str(path), *extra], capture_output=True, text=True)

    def test_valid_380_gib_plan_and_alignment(self):
        p = self.check(fixture())
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn('209717248', p.stdout)
        self.assertIn('1006635007', p.stdout)
        self.assertIn('PLAN_ONLY_NO_PARTITION_CREATED', p.stdout)

    def test_full_disk_rejected(self):
        d = fixture()
        d['partitiontable']['partitions'][2]['size'] = 1046476767
        self.assertNotEqual(self.check(d).returncode, 0)

    def test_wrong_disk_id_rejected(self):
        d = fixture()
        d['partitiontable']['device'] = '/dev/sdb'
        self.assertNotEqual(self.check(d).returncode, 0)

    def test_conflicting_partition_rejected(self):
        d = fixture()
        d['partitiontable']['partitions'].append({'node': '/dev/sda4', 'start': 209717248,
            'size': 796917760, 'type': LINUX, 'name': 'OTHER', 'uuid': 'another-id'})
        self.assertNotEqual(self.check(d).returncode, 0)

    def test_existing_exact_partition_is_noop(self):
        d = fixture()
        d['partitiontable']['partitions'].append({'node': '/dev/sda4', 'start': 209717248,
            'size': 796917760, 'type': LINUX, 'name': 'SDI_CEPH_OSD', 'uuid': 'partition-id'})
        p = self.check(d)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn('ALREADY_EXISTS_UNFORMATTED_CANDIDATE', p.stdout)

    def test_unsafe_os_lvm_type_rejected(self):
        d = fixture()
        d['partitiontable']['partitions'][2]['type'] = LINUX
        self.assertNotEqual(self.check(d).returncode, 0)

    def test_apply_always_refused(self):
        proc = subprocess.run(['bash', str(SCRIPT), '--apply', '--node', 'pve1',
                               '--disk', '/dev/sda', '--size-gib', '380'],
                              capture_output=True, text=True)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn('REFUSED', proc.stderr)

    def test_no_test_fixture_can_enable_apply(self):
        d = fixture()
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'table.json'
            path.write_text(json.dumps(d))
            proc = subprocess.run(['bash', str(SCRIPT), '--apply', '--node', 'pve1',
                                   '--disk', '/dev/sda', '--size-gib', '380',
                                   '--fixture', str(path)], capture_output=True, text=True)
            self.assertNotEqual(proc.returncode, 0)


if __name__ == '__main__':
    unittest.main()
