#!/usr/bin/env bash
set -euo pipefail

if [[ $EUID -ne 0 ]]; then
   echo "Ejecuta este script como root o con sudo: sudo bash $0"
   exit 1
fi

echo "=== Analizando recursos asignados a la VM ==="

# 1. Detectar hilos de CPU (dejando 1 hilo libre para el SO de la VM si hay > 2)
TOTAL_THREADS=$(nproc)
if [ "$TOTAL_THREADS" -gt 2 ]; then
    OLLAMA_THREADS=$((TOTAL_THREADS - 1))
else
    OLLAMA_THREADS=$TOTAL_THREADS
fi

# 2. Detectar RAM total en GB
TOTAL_RAM_GB=$(free -g | awk '/^Mem:/{print $2}')

# 3. Detectar si hay GPU NVIDIA disponible
HAS_GPU=0
if command -v nvidia-smi &> /dev/null && nvidia-smi -L &> /dev/null; then
    HAS_GPU=1
fi

# 4. Ajustar ventana de contexto según hardware disponible
if [ "$HAS_GPU" -eq 1 ]; then
    CTX_LEN=8192
    FLASH_ATTN=1
    echo "-> GPU NVIDIA detectada. Habilitando Flash Attention y contexto ampliado ($CTX_LEN)."
else
    FLASH_ATTN=0
    if [ "$TOTAL_RAM_GB" -ge 24 ]; then
        CTX_LEN=8192
    elif [ "$TOTAL_RAM_GB" -ge 12 ]; then
        CTX_LEN=4096
    else
        CTX_LEN=2048
    fi
    echo "-> Modo solo CPU/RAM detectado (${TOTAL_RAM_GB}GB RAM, ${TOTAL_THREADS} hilos)."
    echo "-> Asignando $OLLAMA_THREADS hilos a Ollama y contexto seguro de $CTX_LEN tokens."
fi

# 5. Crear directorio y archivo drop-in de systemd para Ollama
OVERRIDE_DIR="/etc/systemd/system/ollama.service.d"
OVERRIDE_FILE="$OVERRIDE_DIR/override.conf"

mkdir -p "$OVERRIDE_DIR"

cat <<EOF > "$OVERRIDE_FILE"
[Service]
# Mantiene el modelo cargado en RAM/VRAM indefinidamente para cero latencia de carga
Environment="OLLAMA_KEEP_ALIVE=-1"
# Enfoca todos los recursos en una sola peticion a la vez (maxima velocidad por consulta)
Environment="OLLAMA_NUM_PARALLEL=1"
# Mantiene solo 1 modelo en memoria para no fragmentar ni llenar la RAM/VRAM
Environment="OLLAMA_MAX_LOADED_MODELS=1"
# Hilos de CPU asignados (reserva margen para el SO de la VM)
Environment="OLLAMA_NUM_THREADS=$OLLAMA_THREADS"
# Longitud de contexto ajustada a la capacidad de la VM
Environment="OLLAMA_CONTEXT_LENGTH=$CTX_LEN"
# Flash Attention (activo si hay GPU)
Environment="OLLAMA_FLASH_ATTENTION=$FLASH_ATTN"
# Limite de memoria del servicio al 88% de la RAM de la VM para evitar cuelgues por OOM
MemoryMax=88%
EOF

echo "=== Aplicando cambios y reiniciando servicio Ollama ==="
systemctl daemon-reload
systemctl restart ollama

# 6. Verificación básica del estado
sleep 2
if systemctl is-active --quiet ollama; then
    echo "OK: Ollama reiniciado y funcionando con la nueva configuracion."
    echo "Archivo generado en: $OVERRIDE_FILE"
else
    echo "ERROR: Ollama no pudo iniciar. Revisa con: journalctl -u ollama -n 30"
    exit 1
fi
