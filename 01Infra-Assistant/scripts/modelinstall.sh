#!/usr/bin/env bash
set -euo pipefail

echo ">>> [1/5] Checking system dependencies (Python, Git, Curl)..."

# Función para verificar e instalar un paquete si no existe
check_and_install() {
    local cmd="$1"
    local pkg="$2"
    if ! command -v "$cmd" &> /dev/null; then
        echo "  - $cmd not found. Installing $pkg..."
        sudo apt-get update -qq
        sudo apt-get install -y "$pkg"
    else
        echo "  - $cmd found: $(command -v "$cmd")"
    fi
}

# Verificar Python 3 del sistema (el que usaremos para el venv)
if [ ! -x /usr/bin/python3 ]; then
    echo "  - /usr/bin/python3 not found. Installing..."
    sudo apt-get update -qq
    sudo apt-get install -y python3 python3-pip python3-venv
else
    echo "  - System python3 found: $(/usr/bin/python3 --version)"
fi

# Asegurar pip y venv del sistema (pueden faltar aunque python3 exista)
if ! /usr/bin/python3 -m pip --version &> /dev/null; then
    echo "  - python3-pip not found. Installing..."
    sudo apt-get install -y python3-pip
fi
if ! /usr/bin/python3 -m venv --help &> /dev/null; then
    echo "  - python3-venv not found. Installing..."
    sudo apt-get install -y python3-venv
fi

# Verificar Git y Curl
check_and_install git git
check_and_install curl curl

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

echo ">>> [4/5] Installing Python dependencies (using system Python + virtual environment)..."
# Create venv using the SYSTEM python to avoid PEP 668 and Python 3.14 compatibility issues
if [ ! -d "venv" ]; then
    /usr/bin/python3 -m venv venv
fi
source venv/bin/activate

# Upgrade pip inside the venv to avoid old pip issues
pip install --upgrade pip
pip install -r requirements.txt

echo ">>> [5/5] Starting ollama-scout interactive mode..."
echo ">>> Follow the on-screen prompts to scan hardware, choose a use case, and pull a model."
echo ""
python main.py -i
