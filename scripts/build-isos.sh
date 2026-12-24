#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
BASE_ISO="${1:-}"
if [[ -z "$BASE_ISO" || ! -f "$BASE_ISO" ]]; then
  echo 'Gebruik: scripts/build-isos.sh base-iso/proxmox-ve_9.X-Y.iso' >&2
  exit 2
fi
[[ -d generated/answers && -d generated/firstboot ]] || { echo 'Voer eerst python3 render.py uit'; exit 2; }
echo 'De ISO-installatie WIST DE GESELECTEERDE DISK. Verifieer VM en disk voor installatie.'
read -rp 'Typ BUILD om de ISO-bestanden lokaal te maken: ' REPLY
[[ "$REPLY" == 'BUILD' ]] || exit 1
# Require the current user can write workdir; don't give container blanket host privileges.
docker build -t sdi-proxmox-iso-builder -f builder/Dockerfile builder
mkdir -p output
for answer in generated/answers/*.toml; do
  name="$(basename "$answer" .toml)"
  echo "=== ${name}: validate ==="
  docker run --rm --user "$(id -u):$(id -g)" -v "$PWD:/work" \
    sdi-proxmox-iso-builder validate-answer "/work/${answer}"
  echo "=== ${name}: prepare ISO ==="
  docker run --rm --user "$(id -u):$(id -g)" -v "$PWD:/work" \
    sdi-proxmox-iso-builder prepare-iso \
    --fetch-from iso \
    --answer-file "/work/${answer}" \
    --on-first-boot "/work/generated/firstboot/${name}.sh" \
    --output "/work/output/${name}-auto.iso" \
    "/work/${BASE_ISO}"
  docker run --rm --user "$(id -u):$(id -g)" -v "$PWD:/work" \
    sdi-proxmox-iso-builder inspect-iso "/work/output/${name}-auto.iso"
done
sha256sum output/*.iso > output/SHA256SUMS
ls -lh output/*.iso
printf '\nKlaar. Dit bewijst alleen dat ISO-builds slaagden, niet dat hardware/netwerk klopt.\n'
