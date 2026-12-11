#!/usr/bin/env bash
set -euo pipefail

echo ">>> Instalando/verificando Ollama..."

# 1. Instalar solo si no existe
if command -v ollama &> /dev/null; then
    echo ">>> Ollama ya instalado: $(ollama --version 2>/dev/null || true)"
else
    echo ">>> Descargando e instalando Ollama..."
    curl -fsSL https://ollama.com/install.sh | sh
fi

# 2. Asegurar que el servicio está habilitado e iniciado
echo ">>> Iniciando servicio ollama..."
sudo systemctl enable --now ollama

# 3. Esperar a que la API responda
echo ">>> Esperando a que la API responda..."
for i in {1..30}; do
    if curl -fsS http://127.0.0.1:11434/api/version > /dev/null 2>&1; then
        break
    fi
    sleep 1
done

# 4. Verificación final
echo ">>> Verificando..."
if ! systemctl is-active --quiet ollama; then
    echo "❌ El servicio no está activo. Logs recientes:"
    sudo journalctl -u ollama -n 20 --no-pager
    exit 1
fi

API_VERSION=$(curl -fsS http://127.0.0.1:11434/api/version | grep -o '"version":"[^"]*"' | cut -d'"' -f4)
echo "✅ Ollama listo. Versión del servidor: ${API_VERSION:-desconocida}"
