#!/usr/bin/env python3
import json
import os
import subprocess
import tempfile
import time
from pathlib import Path

DEST = Path("/var/lib/prometheus/node-exporter/sdi-cluster.prom")

result = subprocess.run(
    ["pvesh", "get", "/cluster/resources", "--output-format", "json"],
    check=True,
    capture_output=True,
    text=True,
    timeout=25,
)
resources = json.loads(result.stdout)

def label(value):
    return json.dumps(str(value), ensure_ascii=True)

metrics = {
    "sdi_node_online": ("Node is online", []),
    "sdi_node_cpu_ratio": ("Node CPU usage ratio", []),
    "sdi_node_memory_bytes": ("Node memory usage", []),
    "sdi_guest_present": ("Guest discovered in Proxmox", []),
    "sdi_guest_running": ("Guest is running", []),
    "sdi_guest_cpu_ratio": ("Guest CPU usage ratio", []),
    "sdi_guest_memory_bytes": ("Guest memory usage", []),
}

def add(name, labels, value):
    values = ",".join(
        f"{key}={label(val)}" for key, val in labels.items()
    )
    metrics[name][1].append(f"{name}{{{values}}} {value}")

for item in resources:
    kind = item.get("type")

    if kind == "node":
        labels = {"node": item.get("node", "unknown")}
        add("sdi_node_online", labels,
            int(item.get("status") == "online"))
        add("sdi_node_cpu_ratio", labels,
            float(item.get("cpu") or 0))
        add("sdi_node_memory_bytes", labels,
            int(item.get("mem") or 0))

    elif kind in ("qemu", "lxc"):
        labels = {
            "node": item.get("node", "unknown"),
            "vmid": item["vmid"],
            "type": kind,
            "name": item.get("name", ""),
        }
        add("sdi_guest_present", labels, 1)
        add("sdi_guest_running", labels,
            int(item.get("status") == "running"))
        add("sdi_guest_cpu_ratio", labels,
            float(item.get("cpu") or 0))
        add("sdi_guest_memory_bytes", labels,
            int(item.get("mem") or 0))

lines = []
for name, (description, values) in metrics.items():
    lines.extend([
        f"# HELP {name} {description}",
        f"# TYPE {name} gauge",
        *values,
    ])

lines.extend([
    "# HELP sdi_collection_timestamp_seconds Last successful collection",
    "# TYPE sdi_collection_timestamp_seconds gauge",
    f"sdi_collection_timestamp_seconds {int(time.time())}",
])

DEST.parent.mkdir(parents=True, exist_ok=True)

with tempfile.NamedTemporaryFile(
    mode="w",
    dir=DEST.parent,
    prefix=".sdi-",
    delete=False,
) as temp:
    temp.write("\n".join(lines) + "\n")
    temporary = temp.name

os.chmod(temporary, 0o644)
os.replace(temporary, DEST)

print("DISCOVERY PASS:", sum(
    1 for x in resources if x.get("type") in ("qemu", "lxc")
), "guests")
