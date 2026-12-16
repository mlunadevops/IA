#!/usr/bin/env bash
set -euo pipefail

TEMPLATE_NAME="debian-12-standard_12.12-1_amd64.tar.zst"
TEMPLATE_STORAGE="local"

# Ensure the script is run as root on the Proxmox host
if [ "$(id -u)" -ne 0 ]; then
    echo "❌ This script must be run as root on the Proxmox VE host."
    exit 1
fi

if ! command -v pct &> /dev/null || ! command -v pveam &> /dev/null; then
    echo "❌ Proxmox CLI tools (pct/pveam) were not found. Run this on your Proxmox host."
    exit 1
fi

echo "=================================================================="
echo "   Proxmox LXC Interactive Provisioner (${TEMPLATE_NAME})"
echo "=================================================================="
echo ">>> This script will update the Proxmox template catalog, download"
echo "    '${TEMPLATE_NAME}', detect your host hardware resources, and"
echo "    create an optimized unprivileged Debian 12 LXC container."
echo ""

# 1. Update template catalog and download Debian 12 template
echo ">>> Updating Proxmox appliance template catalog..."
pveam update

if pveam list "$TEMPLATE_STORAGE" | grep -q "$TEMPLATE_NAME"; then
    echo ">>> Template '${TEMPLATE_NAME}' is already downloaded in '${TEMPLATE_STORAGE}'."
else
    echo ">>> Downloading '${TEMPLATE_NAME}' to '${TEMPLATE_STORAGE}'..."
    pveam download "$TEMPLATE_STORAGE" "$TEMPLATE_NAME"
fi

# 2. Detect host hardware & storage resources
TOTAL_CORES=$(nproc)
TOTAL_RAM_MB=$(free -m | awk '/^Mem:/ {print $2}')
AVAIL_RAM_MB=$(free -m | awk '/^Mem:/ {print $7}')
RECOMMENDED_RAM_MB=$(( TOTAL_RAM_MB > 2048 ? TOTAL_RAM_MB - 2048 : TOTAL_RAM_MB / 2 ))
NEXT_CTID=$(pvesh get /cluster/nextid 2>/dev/null || echo "202")

# Detect storages that support container rootdir
AVAILABLE_STORAGES=$(pvesm status -content rootdir 2>/dev/null | awk 'NR>1 {print $1}')
DEFAULT_STORAGE=$(echo "$AVAILABLE_STORAGES" | grep -E '^local-lvm$' || echo "$AVAILABLE_STORAGES" | head -n1)
DEFAULT_STORAGE=${DEFAULT_STORAGE:-local-lvm}

echo ""
echo "=================================================================="
echo "   Detected Proxmox Host Resources"
echo "=================================================================="
echo " • CPU Cores Available : ${TOTAL_CORES} cores"
echo " • Memory (RAM)        : ${AVAIL_RAM_MB} MB available / ${TOTAL_RAM_MB} MB total"
echo " • Container Storages  :"
pvesm status -content rootdir 2>/dev/null | awk 'NR==1 {printf "     %-15s %-10s %-12s %-12s\n", $1, $2, $4, $5} NR>1 {printf "     %-15s %-10s %-12s %-12s\n", $1, $2, $4" KB", $5" KB"}'
echo "=================================================================="
echo ""

# 3. Interactive prompts for LXC configuration
read -r -p "Enter LXC Container ID [${NEXT_CTID}]: " CTID
CTID=${CTID:-$NEXT_CTID}

if pct status "$CTID" &> /dev/null; then
    echo "❌ Container ID ${CTID} already exists. Please re-run and choose a free ID."
    exit 1
fi

read -r -p "Enter LXC Hostname [ollama-lxc]: " CT_HOSTNAME
CT_HOSTNAME=${CT_HOSTNAME:-ollama-lxc}

read -r -p "Enter Number of CPU Cores (1-${TOTAL_CORES}) [${TOTAL_CORES}]: " CT_CORES
CT_CORES=${CT_CORES:-$TOTAL_CORES}

read -r -p "Enter RAM in MB (recommended max ${RECOMMENDED_RAM_MB} MB) [${RECOMMENDED_RAM_MB}]: " CT_MEMORY
CT_MEMORY=${CT_MEMORY:-$RECOMMENDED_RAM_MB}

read -r -p "Enter Swap in MB [2048]: " CT_SWAP
CT_SWAP=${CT_SWAP:-2048}

read -r -p "Enter Target Storage [${DEFAULT_STORAGE}]: " CT_STORAGE
CT_STORAGE=${CT_STORAGE:-$DEFAULT_STORAGE}

read -r -p "Enter Root Disk Size in GB [35]: " CT_DISK
CT_DISK=${CT_DISK:-35}

# 4. Prompt for root password securely
echo ""
while true; do
    read -r -s -p "Enter root password for the new LXC container: " CT_PASSWORD
    echo ""
    if [ -z "$CT_PASSWORD" ]; then
        echo "⚠️ Password cannot be empty. Please try again."
        continue
    fi
    read -r -s -p "Confirm root password: " CT_PASSWORD_CONFIRM
    echo ""
    if [ "$CT_PASSWORD" != "$CT_PASSWORD_CONFIRM" ]; then
        echo "⚠️ Passwords do not match. Please try again."
    else
        break
    fi
done

# 5. Summary & confirmation
echo ""
echo "=================================================================="
echo "   LXC Configuration Summary"
echo "=================================================================="
echo " • Container ID : ${CTID}"
echo " • Hostname     : ${CT_HOSTNAME}"
echo " • Template     : ${TEMPLATE_STORAGE}:vztmpl/${TEMPLATE_NAME}"
echo " • CPU Cores    : ${CT_CORES}"
echo " • RAM / Swap   : ${CT_MEMORY} MB / ${CT_SWAP} MB"
echo " • Storage      : ${CT_STORAGE} (${CT_DISK} GB)"
echo " • Network      : eth0 (bridge=vmbr0, DHCP)"
echo " • Features     : nesting=1, unprivileged=1, onboot=1"
echo "=================================================================="
read -r -p "Proceed with LXC creation? [Y/n]: " CONFIRM
CONFIRM=${CONFIRM,,}

if [[ "$CONFIRM" == "n" || "$CONFIRM" == "no" ]]; then
    echo ">>> Operation cancelled by user."
    exit 0
fi

# 6. Create and start the LXC container
echo ">>> Creating LXC container ${CTID} (${CT_HOSTNAME})..."
pct create "$CTID" "${TEMPLATE_STORAGE}:vztmpl/${TEMPLATE_NAME}" \
  --hostname "$CT_HOSTNAME" \
  --cores "$CT_CORES" \
  --memory "$CT_MEMORY" \
  --swap "$CT_SWAP" \
  --storage "$CT_STORAGE" \
  --rootfs "${CT_STORAGE}:${CT_DISK}" \
  --net0 name=eth0,bridge=vmbr0,ip=dhcp \
  --features nesting=1 \
  --unprivileged 1 \
  --onboot 1 \
  --password "$CT_PASSWORD"

echo ">>> Starting LXC container ${CTID}..."
pct start "$CTID"

echo ""
echo "✅ LXC container ${CTID} (${CT_HOSTNAME}) created and started successfully!"
echo "   You can enter it immediately with: pct enter ${CTID}"
