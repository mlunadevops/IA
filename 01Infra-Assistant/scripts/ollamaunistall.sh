#!/usr/bin/env bash
set -euo pipefail

echo ">>> Uninstalling Ollama..."

# 1. Stop and disable the service
echo ">>> Stopping and disabling the ollama service..."
sudo systemctl stop ollama 2>/dev/null || true
sudo systemctl disable ollama 2>/dev/null || true

# 2. Remove the service file
echo ">>> Removing the service file..."
sudo rm -f /etc/systemd/system/ollama.service

# 3. Remove the libraries (auto-detect the path)
echo ">>> Removing the libraries..."
if command -v ollama &> /dev/null; then
    LIB_DIR=$(which ollama | tr 'bin' 'lib')
    sudo rm -rf "$LIB_DIR"
fi

# 4. Remove the binary
echo ">>> Removing the binary..."
if command -v ollama &> /dev/null; then
    sudo rm -f "$(which ollama)"
fi

# 5. Remove the user, group and downloaded models
echo ">>> Removing the ollama user and group..."
sudo userdel ollama 2>/dev/null || true
sudo groupdel ollama 2>/dev/null || true

echo ">>> Removing downloaded models..."
sudo rm -rf /usr/share/ollama

# Reload systemd to clear the removed unit
sudo systemctl daemon-reload

echo "✅ Ollama has been uninstalled."
