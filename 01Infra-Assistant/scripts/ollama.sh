#!/usr/bin/env bash
set -euo pipefail

echo ">>> Installing/verifying Ollama..."

# 1. Install only if not already present
if command -v ollama &> /dev/null; then
    echo ">>> Ollama is already installed: $(ollama --version 2>/dev/null || true)"
else
    echo ">>> Downloading and installing Ollama..."
    curl -fsSL https://ollama.com/install.sh | sh
fi

# 2. Ensure the service is enabled and started
echo ">>> Starting ollama service..."
sudo systemctl enable --now ollama

# 3. Wait for the API to respond
echo ">>> Waiting for the API to respond..."
for i in {1..30}; do
    if curl -fsS http://127.0.0.1:11434/api/version > /dev/null 2>&1; then
        break
    fi
    sleep 1
done

# 4. Final verification
echo ">>> Verifying..."
if ! systemctl is-active --quiet ollama; then
    echo "❌ The service is not active. Recent logs:"
    sudo journalctl -u ollama -n 20 --no-pager
    exit 1
fi

API_VERSION=$(curl -fsS http://127.0.0.1:11434/api/version | grep -o '"version":"[^"]*"' | cut -d'"' -f4)
echo "✅ Ollama is ready. Server version: ${API_VERSION:-unknown}"
