#!/usr/bin/env python3
"""Create non-secret inventory and local hashed root credential for lab ISO builder."""
import getpass
import ipaddress
import json
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parent
CONF = ROOT / 'config' / 'cluster.json'
SECRET = ROOT / '.secrets' / 'root-password.hash'


def ask(label, default=None):
    prompt = f'{label} [{default}]: ' if default is not None else f'{label}: '
    v = input(prompt).strip()
    return v or (str(default) if default is not None else '')


def ensure(value, message):
    if not value:
        raise ValueError(message)


def main():
    print('\n=== SDI Proxmox generator (initial installation, NOT recovery) ===')
    print('Controleer VM-disks, NIC en VLAN in de outer Proxmox GUI voordat je een ISO boot.')
    count = int(ask('Aantal Proxmox nodes (1-32)', '3'))
    ensure(1 <= count <= 32, 'Aantal nodes moet 1..32 zijn')
    cluster = ask('Clusternaam', 'lab-cluster')
    ensure(re.fullmatch(r'[a-zA-Z][a-zA-Z0-9-]{1,30}', cluster), 'Ongeldige clusternaam')
    prefix = ask('Node naam prefix', 'pve')
    ensure(re.fullmatch(r'[a-z][a-z0-9-]{0,20}', prefix), 'Ongeldige prefix')
    domain = ask('DNS suffix', 'lab.local')
    ensure(re.fullmatch(r'[A-Za-z0-9.-]+', domain) and '.' in domain, 'Ongeldige domeinnaam')
    cidr = ipaddress.ip_network(ask('Management subnet (CIDR)', '192.168.50.0/24'), strict=True)
    ensure(cidr.version == 4, 'Deze wizard ondersteunt voor nu IPv4')
    gateway = ipaddress.ip_address(ask('Default gateway', '192.168.50.1'))
    ensure(gateway in cidr, 'Gateway valt buiten subnet')
    dns = ipaddress.ip_address(ask('DNS resolver (verplicht: toegewezen/geverifieerd IP)', None))
    first_ip = ipaddress.ip_address(ask('IP van eerste node', '192.168.50.11'))
    ensure(first_ip in cidr, 'Eerste IP buiten subnet')
    print('\nVLAN: access = outer hypervisor tagt VLAN en guest ziet untagged verkeer.')
    print('guest-trunk = guest ziet 802.1Q-tag; gebruik alleen na bevestigde trunk-configuratie.')
    mode = ask('Netwerkprofiel (access / guest-trunk; verplicht kiezen)', None)
    ensure(mode in ('access', 'guest-trunk'), 'Netwerkprofiel onbekend')
    ensure(ask('Heb je de VLAN-modus in outer Proxmox bevestigd? typ JA', '') == 'JA', 'Netwerkprofiel niet bevestigd')
    if mode == 'guest-trunk':
        ensure(ask('Bevestig dat het netwerk tagged VLAN verkeer doorlaat (typ JA)', '') == 'JA', 'Geen bevestigde trunk')
    vlan = int(ask('VLAN-id', '50'))
    ensure(1 <= vlan <= 4094, 'VLAN-ID ongeldig')
    nic = ask('Guest network interface (eerst bevestigen met installer/console)', 'ens18')
    ensure(re.fullmatch(r'[a-zA-Z0-9_.-]{1,25}', nic), 'Ongeldige interfacenaam')
    disk = ask('Installatiedisk (eerst lsblk controleren; wordt volledig gewist)', 'sda')
    ensure(ask('Heb je via console de disknaam en totale grootte geverifieerd? typ JA', '') == 'JA', 'Disk niet bevestigd')
    ensure(re.fullmatch(r'(sd[a-z]+|vd[a-z]+|nvme\d+n\d+)', disk), 'Onverwachte disknaam')
    os_gb = int(ask('PVE hdsize in GiB', '100'))
    ensure(32 <= os_gb <= 4096, 'hdsize buiten 32..4096')
    mail = ask('Echt administrator-mailadres (verplicht)', None)
    ensure(re.fullmatch(r'[^\s@]+@[^\s@]+\.[^\s@]+', mail), 'Ongeldig mailadres')
    pubfile = ask('Pad naar SSH PUBLIC key (.pub) (verplicht)', str(Path.home() / '.ssh' / 'id_ed25519.pub'))
    pubpath = Path(pubfile).expanduser()
    ensure(pubpath.is_file(), 'Public key ontbreekt; maak eerst ssh-keygen -t ed25519 aan')
    pubkey = pubpath.read_text().strip()
    parts = pubkey.split()
    ensure(len(parts) >= 2 and re.fullmatch(r'[A-Za-z0-9+/=]+', parts[1]), 'Ongeldige publieke SSH sleutel')
    pubkey = ' '.join(parts[:2])
    ensure(pubkey.startswith(('ssh-ed25519 ', 'ssh-rsa ', 'ecdsa-sha2-')), 'Ongeldig public key formaat')
    ensure('\n' not in pubkey, 'Gebruik 1 public key per bestand')
    print('\nVoor iedere node kun je een apart IP en outer VM-ID invullen.')
    nodes = []
    reserved = {gateway, dns}  # DNS mag buiten de range of reeds een toegewezen adres zijn.
    for i in range(count):
        name = f'{prefix}{i+1}'
        proposed = first_ip + i
        ip = ipaddress.ip_address(ask(f'{name} IPv4', str(proposed)))
        ensure(ip in cidr and ip not in (cidr.network_address, cidr.broadcast_address, gateway), f'Ongeldig {name} adres')
        ensure(ip not in {ipaddress.ip_address(n['ip']) for n in nodes}, 'Dubbel IP')
        vmid = ask(f'{name} outer VM-ID (optioneel, documentatie)', str(9001 + i))
        ensure(re.fullmatch(r'[0-9]{2,12}', vmid), 'Ongeldig VM-ID')
        nodes.append({'name': name, 'fqdn': f'{name}.{domain}', 'ip': str(ip), 'outer_vmid': vmid})
    print('\nEen nieuw root-wachtwoord wordt lokaal met openssl als SHA-512-crypt hash bewaard.')
    pw = getpass.getpass('Nieuw root-wachtwoord: ')
    again = getpass.getpass('Nogmaals: ')
    ensure(pw == again and len(pw) >= 12, 'Wachtwoorden verschillen of zijn korter dan 12 tekens')
    result = subprocess.run(['openssl', 'passwd', '-6', '-stdin'], input=pw+'\n', text=True, capture_output=True, check=True)
    hash_value = result.stdout.strip()
    ensure(hash_value.startswith('$6$'), 'Hash-generatie mislukt')
    CONF.parent.mkdir(exist_ok=True)
    SECRET.parent.mkdir(exist_ok=True)
    os.chmod(SECRET.parent, 0o700)
    data = {'cluster_name': cluster, 'domain': domain, 'subnet': str(cidr), 'gateway': str(gateway),
            'dns': str(dns), 'network_mode': mode, 'vlan_id': vlan, 'nic': nic,
            'install_disk': disk, 'os_hdsize_gib': os_gb, 'mailto': mail,
            'ssh_public_key': pubkey, 'nodes': nodes}
    CONF.write_text(json.dumps(data, indent=2)+'\n')
    os.chmod(CONF, 0o600)
    SECRET.write_text(hash_value+'\n')
    os.chmod(SECRET, 0o600)
    print(f'\nConfiguratie bewaard: {CONF} (non-secret, maar bevat infrastructuurdata)')
    print(f'Root hash bewaard: {SECRET} (NIET in Git plaatsen)')
    print('Volgende stap: python3 render.py && python3 -m unittest discover -s tests -v')
    print('VOOR ISO-BOOT: controleer daadwerkelijke disk en network VLAN-tag/access in outer GUI.')

if __name__ == '__main__':
    try:
        main()
    except (ValueError, subprocess.CalledProcessError, KeyboardInterrupt, EOFError) as error:
        print(f'AFGEBROKEN: {error}', file=sys.stderr)
        sys.exit(1)
