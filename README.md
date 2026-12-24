<img src="images/banner.svg" alt="proxmox-recovery-kit" width="100%">

### Makes installer files for a Proxmox VE 9 cluster, so an empty server can come back with the right name, network and disks.

**Status:** In progress. Three servers with Ceph storage and failover worked in my lab. A full rebuild that needs no hands is not proven yet.

## Run it

You need Linux or WSL, Python 3.11 or newer, Docker, and an official Proxmox VE 9 ISO.

> **Warning:** the installer wipes the disk you select, without asking again. Check the disk first and never boot it on a machine that holds data.

```bash
python3 wizard.py                     # answers become config/cluster.json
python3 render.py                     # makes the files for every server
bash scripts/check-generated.sh       # checks them
bash scripts/build-isos.sh base-iso/proxmox-ve_9.X-Y.iso
```

The questions and messages are in Dutch. `config/cluster.example.json` shows what the settings look like. All addresses and names in this repository are examples.

After the first boot:

```bash
ansible-playbook -i generated/inventory.yml ansible/preflight.yml
ansible-playbook -i generated/inventory.yml ansible/cluster-create.yml \
  -e approve_new_cluster=YES_NEW_EMPTY_CLUSTER
```

Run the tests with `python3 -m unittest discover -s tests`.

## What it can do

- Makes one installer ISO per server, for 1 to 32 servers
- Checks the settings before it builds anything
- Checks every server and starts a new cluster with Ansible
- Has separate scripts for test guests, WordPress, a CRM, snapshots, firewalls and monitoring
- Refuses the risky steps unless you type an approval word

## What is still open

- Prove a full rebuild from empty servers
- The steps for Ceph disks and failover rules are still done by hand
- The scripts for apps were made for my lab, so read them before you use them
- Translate the messages to English

## Good to know

The files in `generated/`, `output/` and `.secrets/` hold a password hash and keys. They are ignored by Git. Keep it that way.

---

<sub>Made by [thatdudeyoudontknow](https://github.com/thatdudeyoudontknow)</sub>
