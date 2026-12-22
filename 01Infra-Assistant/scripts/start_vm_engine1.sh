#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Uso:
#   ./start_vm_engine.sh                       # modo interactivo
#   ./start_vm_engine.sh ollama    [modelo]
#   ./start_vm_engine.sh llamacpp  [ruta_gguf_o_hf_repo] [puerto]
#   ./start_vm_engine.sh vllm      [modelo_hf] [puerto]
#   ./start_vm_engine.sh verify    <IP_VM> [puerto]
# ==============================================================================

ENGINE="${1:-}"

# ---------- utilidades ----------
print_vm_ips() {
  local ips
  ips="$(hostname -I 2>/dev/null || true)"
  [[ -n "$ips" ]] && echo "IPs detectadas en esta VM: $ips"
}

get_primary_ip() {
  local ips ip
  ips="$(hostname -I 2>/dev/null || true)"
  for ip in $ips; do
    [[ "$ip" != 172.17.* ]] && { echo "$ip"; return 0; }
  done
  echo "${ips%% *}"
}

print_endpoints() {
  local port="$1" primary_ip
  primary_ip="$(get_primary_ip)"
  if [[ -n "$primary_ip" ]]; then
    echo "Listo. Endpoint para Unsloth: http://${primary_ip}:${port}/v1"
  else
    echo "Listo. Endpoint para Unsloth: http://<IP_VM>:${port}/v1"
  fi
}

verify_endpoint() {
  local target_ip="$1" port="$2" base_url="http://${target_ip}:${port}"
  echo "Verificando conectividad hacia ${base_url} ..."
  if curl --noproxy '*' -sS --max-time 5 "${base_url}/v1/models" -o /tmp/unsloth_check.out; then
    echo "OK: ${base_url}/v1/models respondió correctamente."
    head -c 300 /tmp/unsloth_check.out; echo ""
    rm -f /tmp/unsloth_check.out; return 0
  fi
  if curl --noproxy '*' -sS --max-time 5 "${base_url}/" -o /tmp/unsloth_check.out; then
    echo "OK: ${base_url}/ respondió correctamente."
    head -c 300 /tmp/unsloth_check.out; echo ""
    rm -f /tmp/unsloth_check.out; return 0
  fi
  echo "ERROR: No se obtuvo respuesta válida de ${base_url}."
  rm -f /tmp/unsloth_check.out; return 1
}

# ---------- detección de motores ----------
detect_engines() {
  local found=()
  command -v ollama      >/dev/null 2>&1 && found+=(ollama)
  command -v llama-server >/dev/null 2>&1 && found+=(llamacpp)
  command -v vllm        >/dev/null 2>&1 && found+=(vllm)
  printf '%s\n' "${found[@]}"
}

# ---------- permisos root ----------
ensure_root() {
  if [[ $EUID -eq 0 ]]; then
    return 0
  fi
  echo "Este script necesita permisos de root para:"
  echo "  - crear/actualizar el override de systemd de Ollama"
  echo "  - reiniciar el servicio ollama"
  echo "  - (si aplica) abrir puertos / gestionar procesos del motor"
  echo
  echo "Se solicitará tu contraseña de sudo..."
  if ! sudo -v; then
    echo "ERROR: no se obtuvieron permisos de root. Abortando."
    exit 1
  fi
  # Mantener sudo activo mientras corre el script
  ( while true; do sudo -n true; sleep 60; kill -0 "$$" 2>/dev/null || exit; done ) &
  SUDO_KEEPALIVE_PID=$!
  trap 'kill $SUDO_KEEPALIVE_PID 2>/dev/null || true' EXIT
}

# ---------- modo interactivo ----------
interactive_menu() {
  mapfile -t engines < <(detect_engines)
  if [[ ${#engines[@]} -eq 0 ]]; then
    echo "No se detectó ningún motor instalado (ollama, llama-server, vllm)."
    echo "Instala al menos uno y vuelve a ejecutar."
    exit 1
  fi

  echo "Motores detectados en esta VM:"
  local i=1
  for e in "${engines[@]}"; do
    echo "  $i) $e"
    i=$((i+1))
  done
  read -rp "Selecciona motor [1-${#engines[@]}]: " sel
  if ! [[ "$sel" =~ ^[0-9]+$ ]] || (( sel < 1 || sel > ${#engines[@]} )); then
    echo "Selección inválida."; exit 1
  fi
  ENGINE="${engines[$((sel-1))]}"

  case "$ENGINE" in
    ollama)
      mapfile -t models < <(ollama list 2>/dev/null | awk 'NR>1 {print $1}')
      if [[ ${#models[@]} -gt 0 ]]; then
        echo "Modelos Ollama ya descargados:"
        local j=1
        for m in "${models[@]}"; do echo "  $j) $m"; j=$((j+1)); done
        echo "  $j) (otro — se hará ollama pull)"
        read -rp "Selecciona modelo [1-$j]: " msel
        if [[ "$msel" =~ ^[0-9]+$ ]] && (( msel >= 1 && msel <= ${#models[@]} )); then
          MODEL="${models[$((msel-1))]}"
        else
          read -rp "Nombre del modelo a descargar (ej: qwen3:4b): " MODEL
        fi
      else
        read -rp "No hay modelos locales. Modelo a descargar (ej: qwen3:4b): " MODEL
      fi
      ;;
    llamacpp)
      read -rp "Ruta .gguf o repo HF: " MODEL
      read -rp "Puerto [8080]: " PORT_INPUT
      PORT="${PORT_INPUT:-8080}"
      ;;
    vllm)
      read -rp "Modelo HF o ruta local: " MODEL
      read -rp "Puerto [8000]: " PORT_INPUT
      PORT="${PORT_INPUT:-8000}"
      ;;
  esac
}

# ---------- flujo principal ----------
if [[ -z "$ENGINE" ]]; then
  interactive_menu
fi

case "$ENGINE" in
  ollama)
    MODEL="${MODEL:-${2:-}}"
    PORT="${PORT:-11434}"
    ensure_root
    export OLLAMA_HOST="0.0.0.0:${PORT}"

    print_vm_ips
    echo "Configurando Ollama con OLLAMA_HOST=${OLLAMA_HOST} ..."

    if command -v systemctl >/dev/null 2>&1 && systemctl list-unit-files ollama.service >/dev/null 2>&1; then
      sudo mkdir -p /etc/systemd/system/ollama.service.d
      printf "[Service]\nEnvironment=\"OLLAMA_HOST=0.0.0.0:%s\"\n" "$PORT" \
        | sudo tee /etc/systemd/system/ollama.service.d/override.conf >/dev/null
      sudo systemctl daemon-reload
      sudo systemctl restart ollama.service
      sleep 2
    else
      nohup ollama serve >/tmp/ollama.log 2>&1 &
      sleep 2
    fi

    if [[ -n "$MODEL" ]]; then
      if ollama list 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "$MODEL"; then
        echo "Modelo '$MODEL' ya está descargado. Se omite el pull."
      else
        echo "Descargando modelo '$MODEL' ..."
        ollama pull "$MODEL"
      fi
    fi

    print_endpoints "$PORT"
    ;;

  llamacpp|llama-server)
    MODEL_ARG="${MODEL:-${2:-}}"
    PORT="${PORT:-${3:-8080}}"
    HOST="0.0.0.0"
    [[ -z "$MODEL_ARG" ]] && { echo "Error: indica ruta .gguf o repo HF."; exit 1; }
    ensure_root
    print_vm_ips
    echo "Iniciando llama-server en ${HOST}:${PORT} ..."
    print_endpoints "$PORT"
    if [[ -f "$MODEL_ARG" ]]; then
      exec llama-server -m "$MODEL_ARG" --host "$HOST" --port "$PORT"
    else
      exec llama-server -hf "$MODEL_ARG" --host "$HOST" --port "$PORT"
    fi
    ;;

  vllm)
    MODEL_ARG="${MODEL:-${2:-}}"
    PORT="${PORT:-${3:-8000}}"
    HOST="0.0.0.0"
    [[ -z "$MODEL_ARG" ]] && { echo "Error: indica modelo HF o ruta local."; exit 1; }
    ensure_root
    print_vm_ips
    echo "Iniciando vLLM en ${HOST}:${PORT} ..."
    print_endpoints "$PORT"
    exec vllm serve "$MODEL_ARG" --host "$HOST" --port "$PORT"
    ;;

  verify)
    TARGET_IP="${2:-}"
    PORT="${3:-11434}"
    [[ -z "$TARGET_IP" ]] && { echo "Error: indica la IP de la VM."; exit 1; }
    verify_endpoint "$TARGET_IP" "$PORT"
    ;;

  *)
    echo "Uso inválido."
    echo "Motores disponibles: ollama | llamacpp | vllm | verify"
    exit 1
    ;;
esac
