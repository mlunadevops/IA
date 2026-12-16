
#!/usr/bin/env bash
set -euo pipefail

echo ">>> Installing/verifying prerequisites and Ollama..."

# Ensure curl, ca-certificates, and zstd are present on minimal distros (like Debian LXC)
MISSING_PKGS=()
if ! command -v curl &> /dev/null; then
    MISSING_PKGS+=(curl)
fi
if [ ! -d /etc/ssl/certs ]; then
    MISSING_PKGS+=(ca-certificates)
fi
if ! command -v zstd &> /dev/null; then
    MISSING_PKGS+=(zstd)
fi

if [ "${#MISSING_PKGS[@]}" -gt 0 ]; then
    if command -v apt-get &> /dev/null; then
        echo ">>> Installing missing prerequisites: ${MISSING_PKGS[*]}..."
        sudo apt-get update -y && sudo apt-get install -y "${MISSING_PKGS[@]}"
    fi
fi

# 1. Install only if not already present
if command -v ollama &> /dev/null; then
    echo ">>> Ollama is already installed: $(ollama --version 2>/dev/null || true)"
else
    echo ">>> Downloading and installing Ollama..."
    curl -fsSL https://ollama.com/install.sh | sh
fi

# 2. Ask whether to expose Ollama on the local network
echo ""
read -r -p "Do you want to expose Ollama on the local network (0.0.0.0:11434)? [y/N]: " expose_choice
expose_choice="${expose_choice,,}" # normalize to lowercase

OVERRIDE_DIR="/etc/systemd/system/ollama.service.d"
OVERRIDE_FILE="${OVERRIDE_DIR}/override.conf"
EXPOSE_ENABLED=false

if [[ "$expose_choice" == "y" || "$expose_choice" == "yes" || "$expose_choice" == "s" || "$expose_choice" == "si" || "$expose_choice" == "sí" ]]; then
    echo ">>> Configuring Ollama to listen on all local interfaces (0.0.0.0)..."
    sudo mkdir -p "$OVERRIDE_DIR"
    cat <<EOF | sudo tee "$OVERRIDE_FILE" > /dev/null
[Service]
Environment="OLLAMA_HOST=0.0.0.0"
EOF
    EXPOSE_ENABLED=true
else
    echo ">>> Keeping Ollama restricted to localhost (127.0.0.1)..."
    if [ -f "$OVERRIDE_FILE" ]; then
        sudo rm -f "$OVERRIDE_FILE"
    fi
fi

# 3. Reload systemd and ensure the service is enabled and started
echo ">>> Starting/restarting ollama service..."
sudo systemctl daemon-reload
sudo systemctl enable --now ollama
sudo systemctl restart ollama

# 4. Wait for the API to respond
echo ">>> Waiting for the API to respond..."
API_READY=false
for i in {1..30}; do
    if curl -fsS http://127.0.0.1:11434/api/version > /dev/null 2>&1; then
        API_READY=true
        break
    fi
    sleep 1
done

# 5. Final verification
echo ">>> Verifying..."
if ! systemctl is-active --quiet ollama || [ "$API_READY" = false ]; then
    echo "❌ The service is not active or API did not respond. Recent logs:"
    sudo journalctl -u ollama -n 20 --no-pager
    exit 1
fi

API_VERSION=$(curl -fsS http://127.0.0.1:11434/api/version | grep -o '"version":"[^"]*"' | cut -d'"' -f4)
echo "✅ Ollama is ready. Server version: ${API_VERSION:-unknown}"

# 6. Detect DHCP IPv4 address if exposed on local network
if [ "$EXPOSE_ENABLED" = true ]; then
    # Detect interface used for default route, then read its assigned IPv4 address
    DEFAULT_IFACE=$(ip -4 route show default 2>/dev/null | awk '{print $5}' | head -n1)
    DHCP_IP=""

    if [ -n "$DEFAULT_IFACE" ]; then
        DHCP_IP=$(ip -4 -o addr show dev "$DEFAULT_IFACE" scope global 2>/dev/null | awk '{print $4}' | cut -d'/' -f1 | head -n1)
    fi

    if [ -z "$DHCP_IP" ]; then
        DHCP_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
    fi

    if [ -n "$DHCP_IP" ]; then
        echo "🌐 Ollama is exposed on the local network."
        echo "   Detected interface: ${DEFAULT_IFACE:-unknown}"
        echo "   Assigned IP: ${DHCP_IP}"
        echo "   API URL: http://${DHCP_IP}:11434"
    else
        echo "⚠️ Ollama is configured on 0.0.0.0, but no active IPv4 address could be detected."
    fi
else
    echo "🔒 Ollama is listening only on http://127.0.0.1:11434"
fi
