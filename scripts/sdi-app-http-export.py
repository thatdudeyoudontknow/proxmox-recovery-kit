#!/usr/bin/env python3
import json
import os
import subprocess
import tempfile
import time
from pathlib import Path

DEST = Path("/var/lib/prometheus/node-exporter/sdi-apps.prom")

NODES = {
    "pve1": "192.168.50.11",
    "pve2": "192.168.50.12",
    "pve3": "192.168.50.13",
}

APPS = {
    9201: ("wordpress", "10.77.0.31"),
    9202: ("wordpress", "10.77.0.32"),
    9203: ("wordpress", "10.77.0.33"),
    9204: ("wordpress", "10.77.0.34"),
    9301: ("dolibarr", "10.77.0.41"),
    9302: ("dolibarr", "10.77.0.42"),
    9303: ("dolibarr", "10.77.0.43"),
}

resources = json.loads(subprocess.check_output(
    ["pvesh", "get", "/cluster/resources",
     "--type", "vm", "--output-format", "json"],
    text=True,
    timeout=20,
))

guests = {
    int(x["vmid"]): x
    for x in resources
    if x.get("type") in ("qemu", "lxc")
}

def esc(value):
    return json.dumps(str(value), ensure_ascii=True)

lines = [
    "# HELP sdi_app_http_up HTTP application availability",
    "# TYPE sdi_app_http_up gauge",
    "# HELP sdi_app_http_status_code Last HTTP response code",
    "# TYPE sdi_app_http_status_code gauge",
    "# HELP sdi_app_probe_duration_seconds Probe duration",
    "# TYPE sdi_app_probe_duration_seconds gauge",
]

for vmid, (app, ip) in APPS.items():
    guest = guests.get(vmid, {})
    node = guest.get("node", "missing")
    status = 0
    duration = 0.0

    if node in NODES and guest.get("status") == "running":
        cmd = [
            "curl", "-fsSL",
            "--connect-timeout", "3",
            "--max-time", "8",
            "--max-redirs", "3",
            "-o", "/dev/null",
            "-w", "%{http_code}",
            f"http://{ip}/",
        ]

        if node != "pve1":
            cmd = [
                "ssh", "-n",
                "-o", "BatchMode=yes",
                "-o", "StrictHostKeyChecking=yes",
                "-o", "UserKnownHostsFile=/root/.ssh/sdi-app-known-hosts",
                "-o", "ConnectTimeout=5",
                f"root@{NODES[node]}",
                *cmd,
            ]

        start = time.monotonic()
        try:
            result = subprocess.run(
                cmd, capture_output=True, text=True,
                timeout=15,
            )
            status = int(result.stdout.strip() or "0")
            if result.returncode != 0:
                status = 0
        except (OSError, ValueError, subprocess.TimeoutExpired):
            status = 0
        duration = time.monotonic() - start

    labels = (
        f'vmid="{vmid}",app={esc(app)},'
        f'node={esc(node)}'
    )
    up = int(200 <= status < 400)

    lines.extend([
        f"sdi_app_http_up{{{labels}}} {up}",
        f"sdi_app_http_status_code{{{labels}}} {status}",
        f"sdi_app_probe_duration_seconds{{{labels}}} {duration:.3f}",
    ])

    print(f"APP {'UP' if up else 'DOWN'}: {vmid} {app} {node}")

lines.extend([
    "# HELP sdi_app_collection_timestamp_seconds Last application collection",
    "# TYPE sdi_app_collection_timestamp_seconds gauge",
    f"sdi_app_collection_timestamp_seconds {int(time.time())}",
])

DEST.parent.mkdir(parents=True, exist_ok=True)

with tempfile.NamedTemporaryFile(
    mode="w", dir=DEST.parent,
    prefix=".sdi-app-", delete=False
) as f:
    f.write("\n".join(lines) + "\n")
    temp = f.name

os.chmod(temp, 0o644)
os.replace(temp, DEST)
