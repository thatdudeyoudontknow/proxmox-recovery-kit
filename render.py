#!/usr/bin/env python3
"""Generate per-node Proxmox 9.x TOML answer files, one-shot first boot and Ansible inventory.

This is a local renderer, NOT an infrastructure deployer. Validate using the vendor tool.
"""
import ipaddress
import json
import os
from pathlib import Path
import re
import shlex
import sys
import tomli as tomllib

ROOT = Path(__file__).resolve().parent
CONFIG = ROOT / 'config' / 'cluster.json'
HASHFILE = ROOT / '.secrets' / 'root-password.hash'
OUT = ROOT / 'generated'


def quote_toml(v):
    return json.dumps(v, ensure_ascii=True)


def read_config():
    c = json.loads(CONFIG.read_text())
    nodes = c['nodes']
    if not (1 <= len(nodes) <= 32):
        raise ValueError('Verkeerd node-aantal')
    subnet = ipaddress.ip_network(c['subnet'], strict=True)
    if c['network_mode'] not in ('access', 'guest-trunk'):
        raise ValueError('Ongeldig netwerkprofiel')
    if int(c['os_hdsize_gib']) < 32:
        raise ValueError('Disklimiet te laag')
    if not re.fullmatch(r'(sd[a-z]+|vd[a-z]+|nvme\d+n\d+)', c['install_disk']):
        raise ValueError('Disknaam niet toegestaan')
    if not re.fullmatch(r'[a-zA-Z0-9_.-]+', c['nic']):
        raise ValueError('Onveilig NIC-veld')
    if not (1 <= int(c['vlan_id']) <= 4094):
        raise ValueError('Ongeldige VLAN-ID')
    seen = set()
    for n in nodes:
        ip = ipaddress.ip_address(n['ip'])
        if ip not in subnet or ip in [subnet.network_address, subnet.broadcast_address, ipaddress.ip_address(c['gateway'])]:
            raise ValueError('IP buiten subnet/reserved')
        if str(ip) in seen:
            raise ValueError('Dubbel IP')
        seen.add(str(ip))
        if not re.fullmatch(r'[a-z][a-z0-9-]*', n['name']) or not re.fullmatch(r'[a-zA-Z0-9.-]+', n['fqdn']):
            raise ValueError('Ongeldige hostnaam')
    if not re.fullmatch(r'(ssh-ed25519|ssh-rsa|ecdsa-sha2-[A-Za-z0-9-]+) [A-Za-z0-9+/=]+', c['ssh_public_key']):
        raise ValueError('Ongeldige SSH publieke sleutel')
    pw_hash = HASHFILE.read_text().strip()
    if not pw_hash.startswith(('$6$', '$y$')) or '\n' in pw_hash:
        raise ValueError('Geen geldige hash syntax')
    return c, pw_hash


def firstboot(c, node):
    entries = '\n'.join(f"{p['ip']} {p['fqdn']} {p['name']}" for p in c['nodes'] if p['name'] != node['name'])
    ssh = c['ssh_public_key']
    # Constant heredoc delimiters never occur in a normal SSH public key / IP configuration.
    script = '''#!/bin/bash
set -euo pipefail
exec > >(tee -a /var/log/sdi-firstboot.log) 2>&1
printf '[SDI] offline first-boot start %s\\n' "$(date -Is)"
mkdir -p /root/.ssh
chmod 0700 /root/.ssh
touch /root/.ssh/authorized_keys
chmod 0600 /root/.ssh/authorized_keys
if ! grep -Fxq '__PUBKEY__' /root/.ssh/authorized_keys; then
  printf '%s\\n' '__PUBKEY__' >> /root/.ssh/authorized_keys
fi
# Voeg alleen ontbrekende peers toe. De Proxmox-installer heeft de eigen hostname reeds vastgelegd.
while read -r IP FQDN NAME; do
  [[ -z "${IP:-}" ]] && continue
  if ! getent hosts "$NAME" >/dev/null 2>&1; then
    printf '%s %s %s\\n' "$IP" "$FQDN" "$NAME" >> /etc/hosts
  fi
done <<'SDI_HOSTS'
__PEERS__
SDI_HOSTS
# Repo en aanvullende packages gaan pas online via een eigen eenmalige systemd-job.
cat > /usr/local/sbin/sdi-online-init <<'SDI_ONLINE'
#!/bin/bash
set -euo pipefail
exec > >(tee -a /var/log/sdi-online-init.log) 2>&1
[[ -f /var/lib/sdi-online-complete ]] && exit 0
# Fresh lab installation only: keep copies of vendor sources outside apt's active directory.
mkdir -p /root/sdi-original-apt-sources
chmod 0700 /root/sdi-original-apt-sources
for f in \
  /etc/apt/sources.list.d/pve-enterprise.list \
  /etc/apt/sources.list.d/pve-enterprise.sources \
  /etc/apt/sources.list.d/ceph.list \
  /etc/apt/sources.list.d/ceph.sources; do
  if [[ -f "$f" ]]; then
    mv "$f" "/root/sdi-original-apt-sources/$(basename "$f")"
  fi
done
cat > /etc/apt/sources.list.d/pve-no-subscription.sources <<'SDI_APT'
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: trixie
Components: pve-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
SDI_APT
cat > /etc/apt/sources.list.d/ceph.sources <<'SDI_CEPH_APT'
Types: deb
URIs: http://download.proxmox.com/debian/ceph-tentacle
Suites: trixie
Components: no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
SDI_CEPH_APT
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends qemu-guest-agent parted jq curl ca-certificates
# The guest agent is a static service: starting it requires the virtio-serial
# device supplied by the *outer* Proxmox VM configuration.
if [[ -e /dev/virtio-ports/org.qemu.guest_agent.0 ]]; then
  systemctl start qemu-guest-agent.service
  printf '[SDI] QEMU guest agent started.\\n'
else
  printf '[SDI] WARNING: QEMU guest-agent port missing; enable QEMU Guest Agent in outer VM Options and fully restart the VM.\\n'
fi
mkdir -p /var/lib
touch /var/lib/sdi-online-complete
printf '[SDI] online phase success %s\\n' "$(date -Is)"
SDI_ONLINE
chmod 0755 /usr/local/sbin/sdi-online-init
cat > /etc/systemd/system/sdi-online-init.service <<'SDI_SERVICE'
[Unit]
Description=SDI initial online host setup
Wants=network-online.target
After=network-online.target
ConditionPathExists=!/var/lib/sdi-online-complete
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/sdi-online-init
TimeoutStartSec=0
[Install]
WantedBy=multi-user.target
SDI_SERVICE
systemctl daemon-reload
systemctl enable sdi-online-init.service
systemctl start --no-block sdi-online-init.service
printf '[SDI] offline first-boot complete %s\\n' "$(date -Is)"
'''
    script = script.replace('__PUBKEY__', ssh).replace('__PEERS__', entries)
    if c['network_mode'] == 'guest-trunk':
        # Replaces only after explicit confirmation in the wizard. Backups before changes.
        iface = c['nic']
        vlan = c['vlan_id']
        ip_mask = f"{node['ip']}/{ipaddress.ip_network(c['subnet']).prefixlen}"
        network = f'''auto lo
iface lo inet loopback

iface {iface} inet manual

auto vmbr0
iface vmbr0 inet manual
    bridge-ports {iface}
    bridge-stp off
    bridge-fd 0
    bridge-vlan-aware yes
    bridge-vids 2-4094

auto vmbr0.{vlan}
iface vmbr0.{vlan} inet static
    address {ip_mask}
    gateway {c['gateway']}

source /etc/network/interfaces.d/*
'''
        extra = f'''cp -a /etc/network/interfaces /etc/network/interfaces.sdi-prechange
cat > /etc/network/interfaces <<'SDI_NETWORK'
{network}SDI_NETWORK
'''
        # before-network executes before network, so this change is loaded by networking service.
        script = script.replace('# Repo en aanvullende packages gaan pas online', extra + '# Repo en aanvullende packages gaan pas online')
    if len(script.encode()) > 1_000_000:
        raise ValueError('first-boot script groter dan Proxmox limiet')
    return script


def main():
    c, pw_hash = read_config()
    (OUT / 'answers').mkdir(parents=True, exist_ok=True)
    (OUT / 'firstboot').mkdir(parents=True, exist_ok=True)
    prefix = ipaddress.ip_network(c['subnet']).prefixlen
    for node in c['nodes']:
        answer = f'''[global]
keyboard = "en-us"
country = "nl"
fqdn = {quote_toml(node['fqdn'])}
mailto = {quote_toml(c['mailto'])}
timezone = "Europe/Amsterdam"
root-password-hashed = {quote_toml(pw_hash)}

[network]
source = "from-answer"
cidr = {quote_toml(f"{node['ip']}/{prefix}")}
gateway = {quote_toml(c['gateway'])}
dns = {quote_toml(c['dns'])}
filter.ID_NET_NAME = {quote_toml(c['nic'])}

[disk-setup]
filesystem = "ext4"
disk-list = [{quote_toml(c['install_disk'])}]
lvm.hdsize = {int(c['os_hdsize_gib'])}

[first-boot]
source = "from-iso"
ordering = "before-network"
'''
        path = OUT / 'answers' / (node['name']+'.toml')
        path.write_text(answer)
        os.chmod(path, 0o600)
        with path.open('rb') as f:
            tomllib.load(f)
        script = OUT / 'firstboot' / (node['name']+'.sh')
        script.write_text(firstboot(c, node))
        os.chmod(script, 0o700)
    lines = ['# Generated inventory; do not edit by hand', 'all:', '  vars:', f"    cluster_name: {json.dumps(c['cluster_name'])}", '    ansible_user: root', '    ansible_python_interpreter: /usr/bin/python3', '  children:', '    proxmox:', '      hosts:']
    for n in c['nodes']:
        lines += [f"        {n['name']}:", f"          ansible_host: {json.dumps(n['ip'])}"]
    lines += ['    bootstrap:', '      hosts:', f"        {c['nodes'][0]['name']}: {{}}"]
    (OUT / 'inventory.yml').write_text('\n'.join(lines)+'\n')
    print('Bestanden gegenereerd voor', len(c['nodes']), 'nodes:', OUT)
    print('LET OP: gegenereerde TOML en ISO bevatten de root password hash; niet in Git plaatsen.')

if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, KeyError) as error:
        print('FOUT:', error, file=sys.stderr)
        sys.exit(1)
