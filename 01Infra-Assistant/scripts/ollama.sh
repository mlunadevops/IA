#!/usr/bin/env bash
# ollama.sh
# Instala/verifica Ollama, opcionalmente lo expone en la red local, y valida la API.
# Idempotente: reejecutable sin romper nada.
#
# Variables de entorno opcionales:
#   EXPOSE_CHOICE=y|n   # salta la pregunta interactiva de exposición en red
#   FORCE_REINSTALL=1    # fuerza reinstalar Ollama aunque ya esté (no recomendado)

set -euo pipefail

# ─────────────────────────────────────────────────────────────
# Helpers
# ─────────────────────────────────────────────────────────────
die()  { echo "❌ $*" >&2; exit 1; }
warn() { echo "⚠️  $*" >&2; }
ok()   { echo "✅ $*"; }
info() { echo "ℹ️  $*"; }

FORCE_REINSTALL="${FORCE_REINSTALL:-0}"

echo ">>> Installing/verifying prerequisites and Ollama..."

# ─────────────────────────────────────────────────────────────
# 0. Verificar systemd (requisito para el resto del script)
# ─────────────────────────────────────────────────────────────
if ! command -v systemctl &> /dev/null || ! systemctl --version &> /dev/null; then
    die "systemd is not available. This script requires systemd to manage the Ollama service.
   In a container without systemd, run 'ollama serve' manually instead."
fi

# ─────────────────────────────────────────────────────────────
# 1. Prerequisitos del sistema (curl, ca-certificates, zstd)
# ─────────────────────────────────────────────────────────────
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
        # No abortar si apt-get update falla por red/repo caído; usar listas cacheadas
        sudo apt-get update -y || warn "apt-get update failed; continuing with cached lists"
        if ! sudo apt-get install -y "${MISSING_PKGS[@]}"; then
            die "Failed to install prerequisites: ${MISSING_PKGS[*]}"
        fi
        ok "Prerequisites installed: ${MISSING_PKGS[*]}"
    else
        warn "apt-get not available; cannot install prerequisites automatically."
    fi
else
    ok "Prerequisites already present (curl, ca-certificates, zstd)"
fi

# ─────────────────────────────────────────────────────────────
# 2. Instalar Ollama (idempotente)
# ─────────────────────────────────────────────────────────────
if command -v ollama &> /dev/null && [ "$FORCE_REINSTALL" != "1" ]; then
    ok "Ollama is already installed: $(ollama --version 2>/dev/null || true)"
elif command -v ollama &> /dev/null && [ "$FORCE_REINSTALL" = "1" ]; then
    info "FORCE_REINSTALL=1 — reinstalling Ollama..."
    curl -fsSL https://ollama.com/install.sh | sh
    ok "Ollama reinstalled"
else
    echo ">>> Downloading and installing Ollama..."
    curl -fsSL https://ollama.com/install.sh | sh
fi

# Verificar que el binario quedó en PATH antes de continuar con systemd
if ! command -v ollama &> /dev/null; then
    die "ollama binary not found after install. Check PATH (e.g. export PATH=\$PATH:/usr/local/bin)."
fi
ok "ollama binary found at $(command -v ollama)"

# ─────────────────────────────────────────────────────────────
# 3. Decidir exposición en red local (interactivo o por variable)
# ─────────────────────────────────────────────────────────────
echo ""
EXPOSE_CHOICE="${EXPOSE_CHOICE:-}"
if [ -z "$EXPOSE_CHOICE" ]; then
    # No abortar si read recibe EOF (modo no interactivo / CI)
    read -r -p "Do you want to expose Ollama on the local network (0.0.0.0:11434)? [y/N]: " expose_choice || expose_choice="n"
else
    expose_choice="$EXPOSE_CHOICE"
fi
expose_choice="${expose_choice,,}" # normalizar a minúsculas

OVERRIDE_DIR="/etc/systemd/system/ollama.service.d"
OVERRIDE_FILE="${OVERRIDE_DIR}/override.conf"
EXPOSE_ENABLED=false

if [[ "$expose_choice" == "y" || "$expose_choice" == "yes" || "$expose_choice" == "s" || "$expose_choice" == "si" || "$expose_choice" == "sí" ]]; then
    echo ">>> Configuring Ollama to listen on all local interfaces (0.0.0.0:11434)..."
    sudo mkdir -p "$OVERRIDE_DIR"
    cat <<EOF | sudo tee "$OVERRIDE_FILE" > /dev/null
[Service]
Environment="OLLAMA_HOST=0.0.0.0:11434"
EOF
    EXPOSE_ENABLED=true
else
    echo ">>> Keeping Ollama restricted to localhost (127.0.0.1:11434)..."
    if [ -f "$OVERRIDE_FILE" ]; then
        sudo rm -f "$OVERRIDE_FILE"
    fi
fi

# ─────────────────────────────────────────────────────────────
# 4. Reload systemd y arrancar/reiniciar el servicio
# ─────────────────────────────────────────────────────────────
echo ">>> Starting/restarting ollama service..."
sudo systemctl daemon-reload
sudo systemctl enable --now ollama
sudo systemctl restart ollama

# ─────────────────────────────────────────────────────────────
# 5. Esperar a que la API responda (hasta 30s)
# ─────────────────────────────────────────────────────────────
echo ">>> Waiting for the API to respond..."
API_READY=false
for i in {1..30}; do
    if curl -fsS http://127.0.0.1:11434/api/version > /dev/null 2>&1; then
        API_READY=true
        break
    fi
    sleep 1
done

# ─────────────────────────────────────────────────────────────
# 6. Verificación final del servicio y la API
# ─────────────────────────────────────────────────────────────
echo ">>> Verifying..."
if ! systemctl is-active --quiet ollama || [ "$API_READY" = false ]; then
    echo "❌ The service is not active or API did not respond. Recent logs:"
    sudo journalctl -u ollama -n 20 --no-pager
    exit 1
fi

# Parseo robusto del JSON (sin depender de grep sobre formato específico)
API_VERSION=$(curl -fsS http://127.0.0.1:11434/api/version 2>/dev/null | python3 -c "
import json,sys
try:
    print(json.load(sys.stdin).get('version','unknown'))
except Exception:
    print('unknown')
" 2>/dev/null || echo "unknown")
ok "Ollama is ready. Server version: ${API_VERSION}"

# ─────────────────────────────────────────────────────────────
# 7. Verificar que realmente escucha en 0.0.0.0 si se expuso
# ─────────────────────────────────────────────────────────────
if [ "$EXPOSE_ENABLED" = true ]; then
    if command -v ss &> /dev/null && ss -tlnp 2>/dev/null | grep -q ':11434.*0\.0\.0\.0'; then
        ok "Ollama is listening on 0.0.0.0:11434"
    elif command -v ss &> /dev/null; then
        warn "Override written but 'ss' does not show 0.0.0.0:11434. Check: journalctl -u ollama -n 20"
    else
        warn "'ss' not available; cannot verify bind address. Check manually: curl http://<ip>:11434/api/version"
    fi
fi

# ─────────────────────────────────────────────────────────────
# 8. Detectar IP DHCP si está expuesto en la red local
# ─────────────────────────────────────────────────────────────
if [ "$EXPOSE_ENABLED" = true ]; then
    DEFAULT_IFACE=$(ip -4 route show default 2>/dev/null | awk '{print $5}' | head -n1 || true)
    DHCP_IP=""

    if [ -n "$DEFAULT_IFACE" ]; then
        DHCP_IP=$(ip -4 -o addr show dev "$DEFAULT_IFACE" scope global 2>/dev/null | awk '{print $4}' | cut -d'/' -f1 | head -n1 || true)
    fi

    if [ -z "$DHCP_IP" ]; then
        DHCP_IP=$(hostname -I 2>/dev/null | awk '{print $1}' || true)
    fi

    if [ -n "$DHCP_IP" ]; then
        echo "🌐 Ollama is exposed on the local network."
        echo "   Detected interface: ${DEFAULT_IFACE:-unknown}"
        echo "   Assigned IP: ${DHCP_IP}"
        echo "   API URL: http://${DHCP_IP}:11434"
    else
        warn "Ollama is configured on 0.0.0.0, but no active IPv4 address could be detected."
    fi
else
    echo "🔒 Ollama is listening only on http://127.0.0.1:11434"
fi

echo ""
ok "Done."
