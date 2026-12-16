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

# Convert dotted subnet mask (e.g. 255.255.255.0) to CIDR prefix (e.g. 24), or pass through numeric CIDR
mask_to_cidr() {
    local input="$1"
    input="${input#/}"

    if [[ "$input" =~ ^[0-9]+$ ]] && [ "$input" -ge 1 ] && [ "$input" -le 32 ]; then
        echo "$input"
        return 0
    fi

    if [[ "$input" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        local cidr=0
        IFS='.' read -r o1 o2 o3 o4 <<< "$input"
        for octet in "$o1" "$o2" "$o3" "$o4"; do
            case "$octet" in
                255) cidr=$((cidr + 8)) ;;
                254) cidr=$((cidr + 7)) ;;
                252) cidr=$((cidr + 6)) ;;
                248) cidr=$((cidr + 5)) ;;
                240) cidr=$((cidr + 4)) ;;
                224) cidr=$((cidr + 3)) ;;
                192) cidr=$((cidr + 2)) ;;
                128) cidr=$((cidr + 1)) ;;
                0)   cidr=$((cidr + 0)) ;;
                *)   return 1 ;;
            esac
        done
        echo "$cidr"
        return 0
    fi

    return 1
}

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

# Detect host default gateway and DNS as helpful defaults for static IP
HOST_GW=$(ip -4 route show default 2>/dev/null | awk '{print $3}' | head -n1)
HOST_GW=${HOST_GW:-192.168.1.1}
HOST_DNS=$(awk '/^nameserver/ {print $2}' /etc/resolv.conf 2>/dev/null | head -n1)
HOST_DNS=${HOST_DNS:-1.1.1.1}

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

# 4. Network configuration: DHCP or Static IP
echo ""
NET_MODE="dhcp"
STATIC_IP=""
STATIC_MASK=""
STATIC_CIDR=""
STATIC_GW=""
STATIC_DNS=""

while true; do
    read -r -p "Use DHCP or Static IP? [dhcp/static] [dhcp]: " net_choice
    net_choice="${net_choice,,}"
    net_choice="${net_choice:-dhcp}"

    if [[ "$net_choice" == "dhcp" || "$net_choice" == "d" ]]; then
        NET_MODE="dhcp"
        break
    elif [[ "$net_choice" == "static" || "$net_choice" == "s" || "$net_choice" == "ip" ]]; then
        NET_MODE="static"
        while true; do
            read -r -p "Enter Static IPv4 Address (e.g. 192.168.1.50): " STATIC_IP
            if [[ "$STATIC_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
                break
            fi
            echo "⚠️ Invalid IPv4 address format. Please try again."
        done

        while true; do
            read -r -p "Enter Subnet Mask or CIDR prefix (e.g. 255.255.255.0 or 24) [24]: " STATIC_MASK
            STATIC_MASK=${STATIC_MASK:-24}
            if STATIC_CIDR=$(mask_to_cidr "$STATIC_MASK"); then
                break
            fi
            echo "⚠️ Invalid subnet mask or CIDR prefix. Please try again."
        done

        while true; do
            read -r -p "Enter Default Gateway [${HOST_GW}]: " STATIC_GW
            STATIC_GW=${STATIC_GW:-$HOST_GW}
            if [[ "$STATIC_GW" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
                break
            fi
            echo "⚠️ Invalid gateway IPv4 address. Please try again."
        done

        while true; do
            read -r -p "Enter DNS Server [${HOST_DNS}]: " STATIC_DNS
            STATIC_DNS=${STATIC_DNS:-$HOST_DNS}
            if [[ "$STATIC_DNS" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
                break
            fi
            echo "⚠️ Invalid DNS IPv4 address. Please try again."
        done
        break
    else
        echo "⚠️ Please enter 'dhcp' or 'static'."
    fi
done

# 5. Prompt for root password securely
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

# Build network and DNS arguments for pct create
if [ "$NET_MODE" = "dhcp" ]; then
    NET_SUMMARY="eth0 (bridge=vmbr0, DHCP)"
    PCT_NET_ARGS=(--net0 "name=eth0,bridge=vmbr0,ip=dhcp")
else
    NET_SUMMARY="eth0 (bridge=vmbr0, Static: ${STATIC_IP}/${STATIC_CIDR}, GW: ${STATIC_GW}, DNS: ${STATIC_DNS})"
    PCT_NET_ARGS=(--net0 "name=eth0,bridge=vmbr0,ip=${STATIC_IP}/${STATIC_CIDR},gw=${STATIC_GW}" --nameserver "$STATIC_DNS")
fi

# 6. Summary & confirmation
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
echo " • Network      : ${NET_SUMMARY}"
echo " • Features     : nesting=1, unprivileged=1, onboot=1"
echo "=================================================================="
read -r -p "Proceed with LXC creation? [Y/n]: " CONFIRM
CONFIRM=${CONFIRM,,}

if [[ "$CONFIRM" == "n" || "$CONFIRM" == "no" ]]; then
    echo ">>> Operation cancelled by user."
    exit 0
fi

# 7. Create and start the LXC container
echo ">>> Creating LXC container ${CTID} (${CT_HOSTNAME})..."
pct create "$CTID" "${TEMPLATE_STORAGE}:vztmpl/${TEMPLATE_NAME}" \
  --hostname "$CT_HOSTNAME" \
  --cores "$CT_CORES" \
  --memory "$CT_MEMORY" \
  --swap "$CT_SWAP" \
  --storage "$CT_STORAGE" \
  --rootfs "${CT_STORAGE}:${CT_DISK}" \
  "${PCT_NET_ARGS[@]}" \
  --features nesting=1 \
  --unprivileged 1 \
  --onboot 1 \
  --password "$CT_PASSWORD"

echo ">>> Starting LXC container ${CTID}..."
pct start "$CTID"

# 8. Resolve container IP address (DHCP or Static)
echo ">>> Waiting for LXC container ${CTID} IPv4 address..."
DHCP_IP=""
if [ "$NET_MODE" = "static" ]; then
    DHCP_IP="$STATIC_IP"
    for _ in {1..15}; do
        DETECTED_IP=$(pct exec "$CTID" -- sh -c "hostname -I 2>/dev/null | awk '{print \$1}'" 2>/dev/null || true)
        if [ -n "$DETECTED_IP" ]; then
            DHCP_IP="$DETECTED_IP"
            break
        fi
        sleep 1
    done
else
    for _ in {1..30}; do
        DETECTED_IP=$(pct exec "$CTID" -- sh -c "hostname -I 2>/dev/null | awk '{print \$1}'" 2>/dev/null || true)
        if [ -n "$DETECTED_IP" ]; then
            DHCP_IP="$DETECTED_IP"
            break
        fi
        sleep 1
    done
fi

echo ""
echo "✅ LXC container ${CTID} (${CT_HOSTNAME}) created and started successfully!"
echo "   Detected IP Address : ${DHCP_IP:-unavailable}"
echo "   Enter container via : pct enter ${CTID}"

# 9. Ask whether to expose Ollama on the local network and show API URL
echo ""
read -r -p "Do you want to expose Ollama on the local network (0.0.0.0:11434)? [y/N]: " expose_ollama
expose_ollama="${expose_ollama,,}"

if [[ "$expose_ollama" == "y" || "$expose_ollama" == "yes" || "$expose_ollama" == "s" || "$expose_ollama" == "si" || "$expose_ollama" == "sí" ]]; then
    pct exec "$CTID" -- sh -c '
        mkdir -p /etc/systemd/system/ollama.service.d
        cat <<EOF > /etc/systemd/system/ollama.service.d/override.conf
[Service]
Environment="OLLAMA_HOST=0.0.0.0"
EOF
        systemctl daemon-reload 2>/dev/null || true
        if systemctl list-unit-files ollama.service >/dev/null 2>&1; then
            systemctl restart ollama
        fi
    '

    if [ -z "$DHCP_IP" ]; then
        DHCP_IP="<LXC_IP>"
    fi

    echo "🌐 Ollama is exposed on the local network."
    echo "   API URL: http://${DHCP_IP}:11434"
else
    echo "🔒 Ollama network exposure was not enabled."
fi
