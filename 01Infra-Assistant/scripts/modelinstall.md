#!/usr/bin/env bash
set -euo pipefail

echo ">>> [1/5] Checking Python 3..."
if command -v python3 &> /dev/null; then
    echo "Python 3 found: $(python3 --version)"
else
    echo "Python 3 not found. Installing..."
    sudo apt update
    sudo apt install -y python3 python3-pip python3-venv
fi

echo ">>> [2/5] Checking Ollama..."
if command -v ollama &> /dev/null; then
    echo "Ollama found: $(ollama --version 2>/dev/null || echo 'version unknown')"
else
    echo "Ollama not found. Installing..."
    curl -fsSL https://ollama.com/install.sh | sh
    sudo systemctl enable --now ollama
fi

# Wait for Ollama API to be ready
echo ">>> Waiting for Ollama API..."
for i in {1..30}; do
    if curl -fsS http://127.0.0.1:11434/api/version > /dev/null 2>&1; then
        echo "Ollama API is ready."
        break
    fi
    sleep 1
done

echo ">>> [3/5] Cloning ollama-scout..."
if [ ! -d "$HOME/ollama-scout" ]; then
    git clone https://github.com/sandy-sp/ollama-scout.git "$HOME/ollama-scout"
else
    echo "ollama-scout directory already exists, skipping clone."
fi

cd "$HOME/ollama-scout"

echo ">>> [4/5] Installing Python dependencies (using virtual environment)..."
# Create venv to avoid PEP 668 externally-managed-environment errors on Ubuntu 24.04
if [ ! -d "venv" ]; then
    python3 -m venv venv
fi
source venv/bin/activate
pip install -r requirements.txt

echo ">>> [5/5] Starting ollama-scout interactive mode..."
echo ">>> Follow the on-screen prompts to scan hardware, choose a use case, and pull a model."
echo ""
python main.py -i
