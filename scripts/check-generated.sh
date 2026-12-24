#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
for f in generated/firstboot/*.sh scripts/*.sh; do
  bash -n "$f"
done
python3 -m unittest discover -s tests -v
printf 'Lokale syntax/tests OK. Dit is geen bewijs van succesvolle PVE/ISO-installatie.\n'
