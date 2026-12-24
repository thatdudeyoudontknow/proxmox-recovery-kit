FROM debian:13
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates wget gnupg xorriso && rm -rf /var/lib/apt/lists/*
RUN wget -q https://enterprise.proxmox.com/debian/proxmox-release-trixie.gpg \
    -O /usr/share/keyrings/proxmox-release-trixie.gpg && \
    echo 'deb [signed-by=/usr/share/keyrings/proxmox-release-trixie.gpg] http://download.proxmox.com/debian/pve trixie pve-no-subscription' \
    > /etc/apt/sources.list.d/pve-install.list && \
    apt-get update && apt-get install -y --no-install-recommends proxmox-auto-install-assistant && \
    rm -rf /var/lib/apt/lists/*
WORKDIR /work
ENTRYPOINT ["proxmox-auto-install-assistant"]
