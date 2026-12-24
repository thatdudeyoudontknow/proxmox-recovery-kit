import unittest
import sys
import tempfile
import subprocess
import json
from unittest.mock import patch
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import render

C = {
    'cluster_name': 'clustertest', 'domain': 'lab.internal',
    'subnet': '192.168.50.0/24', 'gateway': '192.168.50.1', 'dns': '192.168.50.1',
    'network_mode': 'access', 'vlan_id': 50, 'nic': 'ens18',
    'install_disk': 'sda', 'os_hdsize_gib': 100,
    'mailto': 'test@example.org',
    'ssh_public_key': 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFakeExampleKey',
    'nodes': [
        {'name': 'pve1', 'fqdn': 'pve1.lab.internal', 'ip': '192.168.50.11', 'outer_vmid': '9001'},
        {'name': 'pve2', 'fqdn': 'pve2.lab.internal', 'ip': '192.168.50.12', 'outer_vmid': '9002'},
    ],
}

class RenderTests(unittest.TestCase):
    def test_access_does_not_rewrite_network(self):
        s = render.firstboot(C, C['nodes'][0])
        self.assertNotIn('/etc/network/interfaces <<', s)
        self.assertIn('pve2.lab.internal', s)
        self.assertNotIn('pve1.lab.internal pve1', s)
        self.assertEqual(subprocess.run(['bash', '-n'], input=s, text=True).returncode, 0)
    def test_trunk_uses_vlan(self):
        c = dict(C, network_mode='guest-trunk')
        s = render.firstboot(c, c['nodes'][0])
        self.assertIn('vmbr0.50', s)
        self.assertIn('interfaces.sdi-prechange', s)
        self.assertEqual(subprocess.run(['bash', '-n'], input=s, text=True).returncode, 0)
    def test_repo_bootstrap_uses_no_subscription_and_preserves_vendor_sources(self):
        s = render.firstboot(C, C['nodes'][0])
        self.assertIn('http://download.proxmox.com/debian/ceph-tentacle', s)
        self.assertIn('Components: no-subscription', s)
        self.assertIn('/root/sdi-original-apt-sources', s)
        self.assertIn('/etc/apt/sources.list.d/ceph.sources', s)
        self.assertNotIn('systemctl enable --now qemu-guest-agent', s)
        self.assertIn('systemctl start qemu-guest-agent.service', s)
        self.assertIn('if [[ -e /dev/virtio-ports/org.qemu.guest_agent.0 ]]', s)
        self.assertEqual(subprocess.run(['bash', '-n'], input=s, text=True).returncode, 0)

    def test_firstboot_embeds_exact_configured_pubkey(self):
        s = render.firstboot(C, C['nodes'][0])
        self.assertIn("grep -Fxq '" + C['ssh_public_key'] + "'", s)
        self.assertIn("printf '%s\\n' '" + C['ssh_public_key'] + "'", s)

    def test_generate_multiple_nodes(self):
        c = dict(C, nodes=C['nodes'] + [
            {'name': 'pve3', 'fqdn': 'pve3.lab.internal', 'ip': '192.168.50.13', 'outer_vmid': '9003'}])
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            config = root / 'cluster.json'
            secret = root / 'pw.hash'
            output = root / 'generated'
            config.write_text(json.dumps(c))
            secret.write_text('$6$lab$safeplaceholderonly\n')
            with patch.object(render, 'CONFIG', config), patch.object(render, 'HASHFILE', secret), patch.object(render, 'OUT', output):
                render.main()
            self.assertEqual(len(list((output / 'answers').glob('*.toml'))), 3)
            self.assertEqual(len(list((output / 'firstboot').glob('*.sh'))), 3)
            for f in (output / 'answers').glob('*.toml'):
                import tomli as tomllib
                data = tomllib.loads(f.read_text())
                self.assertEqual(data['disk-setup']['lvm']['hdsize'], 100)
            for f in (output / 'firstboot').glob('*.sh'):
                self.assertEqual(subprocess.run(['bash', '-n', str(f)]).returncode, 0)

    def test_quote(self):
        self.assertEqual(render.quote_toml('pve1.lab.local'), '"pve1.lab.local"')

if __name__ == '__main__':
    unittest.main()
