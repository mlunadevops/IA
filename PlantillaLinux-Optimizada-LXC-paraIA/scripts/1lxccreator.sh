#!/usr/bin/env bash
set -euo pipefail

TEMPLATE_STORAGE="local"
DEBIAN_TEMPLATE_EXACT="debian-12-standard_12.12-1_amd64.tar.zst"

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
echo "   Proxmox LXC Interactive Provisioner for Ollama"
echo "=================================================================="
echo ">>> This script will update the Proxmox template catalog, let you"
echo "    choose a lightweight Debian 12 or Ubuntu 24.04 template, detect"
echo "    your host resources, create an LXC container, and configure"
echo "    an SSH-enabled user."
echo ""

# 1. Update Proxmox appliance template catalog
echo ">>> Updating Proxmox appliance template catalog..."
pveam update

# 2. Ask user which lightweight OS template to use for Ollama
echo ""
echo "Select lightweight OS template for Ollama:"
echo "  1) Debian 12 (${DEBIAN_TEMPLATE_EXACT})"
echo "  2) Ubuntu 24.04 (lightweight template from Proxmox catalog)"
echo ""

TEMPLATE_NAME=""
OS_LABEL=""

while true; do
    read -r -p "Choose OS template [1/2] [1]: " os_choice
    os_choice="${os_choice:-1}"

    case "$os_choice" in
        1|debian|debian12|"1)")
            OS_LABEL="Debian 12"
            if pveam available | awk '{print $2}' | grep -qx "$DEBIAN_TEMPLATE_EXACT"; then
                TEMPLATE_NAME="$DEBIAN_TEMPLATE_EXACT"
            else
                TEMPLATE_NAME=$(pveam available | awk '{print $2}' | grep -E '^debian-12-standard_.*_amd64\.tar\.(zst|xz|gz)$' | sort -V | tail -n1)
            fi
            if [ -z "$TEMPLATE_NAME" ]; then
                echo "❌ Could not find a Debian 12 standard template in the catalog."
                exit 1
            fi
            break
            ;;
        2|ubuntu|ubuntu24|ubuntu24.04|"2)")
            OS_LABEL="Ubuntu 24.04"
            # Prefer standard/minimal lightweight Ubuntu 24.04 templates over heavier desktop/cloud variants
            TEMPLATE_NAME=$(pveam available | awk '{print $2}' | grep -E '^ubuntu-24\.04-(standard|minimal)_.*_amd64\.tar\.(zst|xz|gz)$' | sort -V | tail -n1)
            if [ -z "$TEMPLATE_NAME" ]; then
                TEMPLATE_NAME=$(pveam available | awk '{print $2}' | grep -E '^ubuntu-24\.04-.*_amd64\.tar\.(zst|xz|gz)$' | sort -V | tail -n1)
            fi
            if [ -z "$TEMPLATE_NAME" ]; then
                echo "❌ Could not find an Ubuntu 24.04 template in the Proxmox catalog."
                exit 1
            fi
            break
            ;;
        *)
            echo "⚠️ Please enter 1 for Debian 12 or 2 for Ubuntu 24.04."
            ;;
    esac
done

echo ">>> Selected OS: ${OS_LABEL} (${TEMPLATE_NAME})"

if pveam list "$TEMPLATE_STORAGE" | awk '{print $1}' | grep -q "$TEMPLATE_NAME"; then
    echo ">>> Template '${TEMPLATE_NAME}' is already downloaded in '${TEMPLATE_STORAGE}'."
else
    echo ">>> Downloading '${TEMPLATE_NAME}' to '${TEMPLATE_STORAGE}'..."
    pveam download "$TEMPLATE_STORAGE" "$TEMPLATE_NAME"
fi

# 3. Detect host hardware & storage resources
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

# 4. Interactive prompts for LXC configuration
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

# 5. Network configuration: DHCP or Static IP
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

# 6. SSH user & password configuration
echo ""
while true; do
    read -r -p "Enter SSH username to create (lowercase letters/digits/underscore/hyphen) [ollama]: " SSH_USER
    SSH_USER=${SSH_USER:-ollama}
    if [[ "$SSH_USER" =~ ^[a-z_][a-z0-9_-]*$ ]] && [ "$SSH_USER" != "root" ]; then
        break
    fi
    echo "⚠️ Invalid username. Use a valid non-root Linux username (e.g. ollama)."
done

while true; do
    read -r -s -p "Enter password for SSH user '${SSH_USER}': " SSH_PASSWORD
    echo ""
    if [ -z "$SSH_PASSWORD" ]; then
        echo "⚠️ Password cannot be empty. Please try again."
        continue
    fi
    read -r -s -p "Confirm password for '${SSH_USER}': " SSH_PASSWORD_CONFIRM
    echo ""
    if [ "$SSH_PASSWORD" != "$SSH_PASSWORD_CONFIRM" ]; then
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

# 7. Summary & confirmation
echo ""
echo "=================================================================="
echo "   LXC Configuration Summary"
echo "=================================================================="
echo " • Container ID : ${CTID}"
echo " • Hostname     : ${CT_HOSTNAME}"
echo " • OS / Template: ${OS_LABEL} (${TEMPLATE_STORAGE}:vztmpl/${TEMPLATE_NAME})"
echo " • CPU Cores    : ${CT_CORES}"
echo " • RAM / Swap   : ${CT_MEMORY} MB / ${CT_SWAP} MB"
echo " • Storage      : ${CT_STORAGE} (${CT_DISK} GB)"
echo " • Network      : ${NET_SUMMARY}"
echo " • SSH User     : ${SSH_USER} (sudo enabled, SSH password auth enabled)"
echo " • Features     : nesting=1, unprivileged=1, onboot=1"
echo "=================================================================="
read -r -p "Proceed with LXC creation? [Y/n]: " CONFIRM
CONFIRM=${CONFIRM,,}

if [[ "$CONFIRM" == "n" || "$CONFIRM" == "no" ]]; then
    echo ">>> Operation cancelled by user."
    exit 0
fi

# 8. Create and start the LXC container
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
  --onboot 1

echo ">>> Starting LXC container ${CTID}..."
pct start "$CTID"

# 9. Resolve container IP address (DHCP or Static)
echo ">>> Waiting for LXC container ${CTID} IPv4 address..."
CT_IP=""
MAX_WAIT=30
if [ "$NET_MODE" = "static" ]; then
    CT_IP="$STATIC_IP"
    MAX_WAIT=15
fi

for _ in $(seq 1 "$MAX_WAIT"); do
    DETECTED_IP=$(pct exec "$CTID" -- sh -c "hostname -I 2>/dev/null | awk '{print \$1}'" 2>/dev/null || true)
    if [ -n "$DETECTED_IP" ]; then
        CT_IP="$DETECTED_IP"
        break
    fi
    sleep 1
done

# 10. Install OpenSSH server, create user with sudo, and enable SSH password authentication
echo ">>> Configuring SSH access and user '${SSH_USER}' inside LXC ${CTID}..."
pct exec "$CTID" -- env SSH_USER="$SSH_USER" SSH_PASSWORD="$SSH_PASSWORD" bash -euo pipefail <<'EOF'
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y --no-install-recommends openssh-server sudo ca-certificates curl

if ! id "$SSH_USER" >/dev/null 2>&1; then
    useradd -m -s /bin/bash "$SSH_USER"
fi

echo "${SSH_USER}:${SSH_PASSWORD}" | chpasswd
usermod -aG sudo "$SSH_USER"

mkdir -p /etc/ssh/sshd_config.d
cat <<SSHCONF > /etc/ssh/sshd_config.d/99-lxc-ssh-user.conf
PasswordAuthentication yes
PermitRootLogin no
AllowUsers ${SSH_USER}
SSHCONF

if [ -f /etc/ssh/sshd_config ]; then
    sed -i 's/^#\?PasswordAuthentication .*/PasswordAuthentication yes/' /etc/ssh/sshd_config
fi

mkdir -p /run/sshd
systemctl enable ssh 2>/dev/null || systemctl enable sshd 2>/dev/null || true
systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null || service ssh restart 2>/dev/null || true
EOF

echo ""
echo "✅ LXC container ${CTID} (${CT_HOSTNAME}) is ready!"
echo "   OS / Template       : ${OS_LABEL} (${TEMPLATE_NAME})"
echo "   Detected IP Address : ${CT_IP:-unavailable}"
echo "   SSH User            : ${SSH_USER}"
if [ -n "$CT_IP" ]; then
    echo "   Connect via SSH     : ssh ${SSH_USER}@${CT_IP}"
else
    echo "   Connect via SSH     : ssh ${SSH_USER}@<LXC_IP>"
fi
echo "   Local console       : pct enter ${CTID}"
