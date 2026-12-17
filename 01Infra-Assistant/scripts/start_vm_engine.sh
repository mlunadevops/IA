#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Uso:
#   ./start_vm_engine.sh ollama    [modelo]
#   ./start_vm_engine.sh llamacpp  [ruta_gguf_o_hf_repo] [puerto]
#   ./start_vm_engine.sh vllm      [modelo_hf] [puerto]
#   ./start_vm_engine.sh verify    <IP_VM> [puerto]
#
# Ejemplos:
#   ./start_vm_engine.sh ollama llama3.2:8b
#   ./start_vm_engine.sh llamacpp /models/qwen2.5-7b-instruct-q4_k_m.gguf 8080
#   ./start_vm_engine.sh vllm Qwen/Qwen2.5-7B-Instruct 8000
#   ./start_vm_engine.sh verify 192.168.1.50 11434
# ==============================================================================

ENGINE="${1:-}"

print_vm_ips() {
  local ips
  ips="$(hostname -I 2>/dev/null || true)"
  if [[ -n "$ips" ]]; then
    echo "IPs detectadas en esta VM: $ips"
  fi
}

verify_endpoint() {
  local target_ip="$1"
  local port="$2"
  local base_url="http://${target_ip}:${port}"

  echo "Verificando conectividad hacia ${base_url} ..."
  if curl --noproxy '*' -sS --max-time 5 "${base_url}/v1/models" -o /tmp/unsloth_check.out; then
    echo "OK: ${base_url}/v1/models respondió correctamente."
    head -c 300 /tmp/unsloth_check.out
    echo ""
    rm -f /tmp/unsloth_check.out
    return 0
  fi

  if curl --noproxy '*' -sS --max-time 5 "${base_url}/" -o /tmp/unsloth_check.out; then
    echo "OK: ${base_url}/ respondió correctamente."
    head -c 300 /tmp/unsloth_check.out
    echo ""
    rm -f /tmp/unsloth_check.out
    return 0
  fi

  echo "ERROR: No se obtuvo respuesta válida de ${base_url} (revisa si el servicio está activo, si la VM tiene red Bridged en Proxmox o si algún firewall bloquea el puerto ${port})."
  rm -f /tmp/unsloth_check.out
  return 1
}

case "$ENGINE" in
  ollama)
    MODEL="${2:-}"
    PORT="11434"
    export OLLAMA_HOST="0.0.0.0:${PORT}"

    print_vm_ips
    echo "Configurando Ollama con OLLAMA_HOST=${OLLAMA_HOST} ..."

    # Si Ollama corre como servicio systemd, intenta actualizar un override para persistencia
    if command -v systemctl >/dev/null 2>&1 && systemctl list-unit-files ollama.service >/dev/null 2>&1; then
      sudo mkdir -p /etc/systemd/system/ollama.service.d
      printf "[Service]\nEnvironment=\"OLLAMA_HOST=0.0.0.0:%s\"\n" "$PORT" | sudo tee /etc/systemd/system/ollama.service.d/override.conf >/dev/null
      sudo systemctl daemon-reload
      sudo systemctl restart ollama.service
      sleep 2
    else
      # Ejecución directa si no hay servicio systemd
      nohup ollama serve >/tmp/ollama.log 2>&1 &
      sleep 2
    fi

    if [[ -n "$MODEL" ]]; then
      echo "Descargando/cargando modelo '$MODEL' ..."
      ollama pull "$MODEL"
    else
      echo "Consejo: pasa un modelo como segundo argumento para descargarlo, ej.: ./start_vm_engine.sh ollama llama3.2:8b"
    fi

    echo "Listo. Endpoint para Unsloth: http://<IP_VM>:${PORT}/v1"
    ;;

  llamacpp|llama-server)
    MODEL_ARG="${2:-}"
    PORT="${3:-8080}"
    HOST="0.0.0.0"

    if [[ -z "$MODEL_ARG" ]]; then
      echo "Error: debes indicar la ruta a un archivo .gguf o un repo de Hugging Face."
      echo "Ejemplo: ./start_vm_engine.sh llamacpp /ruta/modelo.gguf 8080"
      exit 1
    fi

    print_vm_ips
get_primary_ip() {
  local ips ip
  ips="$(hostname -I 2>/dev/null || true)"
  for ip in $ips; do
    if [[ "$ip" != 172.17.* ]]; then
      echo "$ip"
      return 0
    fi
  done
  echo "${ips%% *}"
}

print_endpoints() {
  local port="$1"
  local primary_ip
  primary_ip="$(get_primary_ip)"
  if [[ -n "$primary_ip" ]]; then
    echo "Listo. Endpoint para Unsloth: http://${primary_ip}:${port}/v1"
  else
    echo "Listo. Endpoint para Unsloth: http://<IP_VM>:${port}/v1"
  fi
}
    
    echo "Iniciando llama-server en ${HOST}:${PORT} ..."
    echo "Endpoint para Unsloth: http://<IP_VM>:${PORT}/v1"

    if [[ -f "$MODEL_ARG" ]]; then
      exec llama-server -m "$MODEL_ARG" --host "$HOST" --port "$PORT"
    else
      exec llama-server -hf "$MODEL_ARG" --host "$HOST" --port "$PORT"
    fi
    ;;

  vllm)
    MODEL_ARG="${2:-}"
    PORT="${3:-8000}"
    HOST="0.0.0.0"

    if [[ -z "$MODEL_ARG" ]]; then
      echo "Error: debes indicar el modelo de Hugging Face o ruta local."
      echo "Ejemplo: ./start_vm_engine.sh vllm Qwen/Qwen2.5-7B-Instruct 8000"
      exit 1
    fi

    print_vm_ips
    echo "Iniciando vLLM en ${HOST}:${PORT} ..."
    echo "Endpoint para Unsloth: http://<IP_VM>:${PORT}/v1"

    exec vllm serve "$MODEL_ARG" --host "$HOST" --port "$PORT"
    ;;

  verify)
    TARGET_IP="${2:-}"
    PORT="${3:-11434}"

    if [[ -z "$TARGET_IP" ]]; then
      echo "Error: indica la IP de la VM. Ejemplo: ./start_vm_engine.sh verify 192.168.1.50 11434"
      exit 1
    fi

    verify_endpoint "$TARGET_IP" "$PORT"
    ;;

  *)
    echo "Uso inválido."
    echo "Motores disponibles: ollama | llamacpp | vllm | verify"
    exit 1
    ;;
esac
