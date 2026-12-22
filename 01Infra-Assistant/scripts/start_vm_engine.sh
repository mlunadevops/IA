#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Usage:
#   ./start_vm_engine.sh                       # interactive mode
#   ./start_vm_engine.sh ollama    [model]
#   ./start_vm_engine.sh llamacpp  [gguf_path_or_hf_repo] [port]
#   ./start_vm_engine.sh vllm      [hf_model] [port]
#   ./start_vm_engine.sh verify    <VM_IP> [port]
#
# Flags:
#   --no-warmup     Skip the inference warm-up (max_tokens=1) in autotest
#   --verify-only   Skip engine setup; only run autotest against running engine
# ==============================================================================

# ---------- flag parsing ----------
NO_WARMUP="${NO_WARMUP:-0}"
VERIFY_ONLY="${VERIFY_ONLY:-0}"
ARGS=()
for arg in "$@"; do
  case "$arg" in
    --no-warmup)   NO_WARMUP=1 ;;
    --verify-only) VERIFY_ONLY=1 ;;
    *) ARGS+=("$arg") ;;
  esac
done
set -- "${ARGS[@]}"

ENGINE="${1:-}"

# ---------- utilities ----------
print_vm_ips() {
  local ips
  ips="$(hostname -I 2>/dev/null || true)"
  [[ -n "$ips" ]] && echo "IPs detected on this VM: $ips"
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
    echo "Ready. Endpoint for Unsloth: http://${primary_ip}:${port}/v1"
  else
    echo "Ready. Endpoint for Unsloth: http://<VM_IP>:${port}/v1"
  fi
}

verify_endpoint() {
  local target_ip="$1" port="$2" base_url="http://${target_ip}:${port}"
  echo "Verifying connectivity to ${base_url} ..."
  if curl --noproxy '*' -sS --max-time 5 "${base_url}/v1/models" -o /tmp/unsloth_check.out; then
    echo "OK: ${base_url}/v1/models responded successfully."
    head -c 300 /tmp/unsloth_check.out; echo ""
    rm -f /tmp/unsloth_check.out; return 0
  fi
  if curl --noproxy '*' -sS --max-time 5 "${base_url}/" -o /tmp/unsloth_check.out; then
    echo "OK: ${base_url}/ responded successfully."
    head -c 300 /tmp/unsloth_check.out; echo ""
    rm -f /tmp/unsloth_check.out; return 0
  fi
  echo "ERROR: No valid response from ${base_url}."
  rm -f /tmp/unsloth_check.out; return 1
}

# ---------- engine detection ----------
detect_engines() {
  local found=()
  command -v ollama       >/dev/null 2>&1 && found+=(ollama)
  command -v llama-server >/dev/null 2>&1 && found+=(llamacpp)
  command -v vllm         >/dev/null 2>&1 && found+=(vllm)
  printf '%s\n' "${found[@]}"
}

# ---------- root permissions ----------
ensure_root() {
  if [[ $EUID -eq 0 ]]; then
    return 0
  fi
  echo "This script needs root permissions to:"
  echo "  - create/update the Ollama systemd override"
  echo "  - restart the ollama service"
  echo "  - (if applicable) open ports / manage engine processes"
  echo
  echo "You will be prompted for your sudo password..."
  if ! sudo -v; then
    echo "ERROR: could not obtain root permissions. Aborting."
    exit 1
  fi
  ( while true; do sudo -n true; sleep 60; kill -0 "$$" 2>/dev/null || exit; done ) &
  SUDO_KEEPALIVE_PID=$!
  trap 'kill $SUDO_KEEPALIVE_PID 2>/dev/null || true' EXIT
}

# ---------- checklist helpers ----------
CHECK_ITEMS=()
CHECK_STATUS=()

check_add() {
  CHECK_ITEMS+=("$1")
  CHECK_STATUS+=("$2")   # "ok" or "fail"
}

print_checklist() {
  echo
  echo "==================== VERIFICATION CHECKLIST ===================="
  local i
  for i in "${!CHECK_ITEMS[@]}"; do
    if [[ "${CHECK_STATUS[$i]}" == "ok" ]]; then
      printf "  [✓] %s\n" "${CHECK_ITEMS[$i]}"
    else
      printf "  [✗] %s\n" "${CHECK_ITEMS[$i]}"
    fi
  done
  echo "================================================================"
}

# ---------- generic autotest ----------
autotest_generic() {
  local port="$1"
  local wait_secs="${2:-30}"
  local primary_ip
  primary_ip="$(get_primary_ip)"

  if [[ -z "$primary_ip" ]]; then
    check_add "Primary IP detected" "fail"
    return 1
  fi
  check_add "Primary IP detected: ${primary_ip}" "ok"

  # 1) wait for local endpoint to become ready
  local local_url="http://127.0.0.1:${port}/v1/models"
  local elapsed=0
  local ready=0
  while (( elapsed < wait_secs )); do
    if curl --noproxy '*' -sS --max-time 2 "$local_url" -o /tmp/autotest_local.out 2>/dev/null; then
      ready=1
      break
    fi
    sleep 1
    elapsed=$((elapsed + 1))
  done

  if [[ $ready -eq 1 ]]; then
    check_add "Local endpoint ${local_url} responds (after ${elapsed}s)" "ok"
  else
    check_add "Local endpoint ${local_url} responds within ${wait_secs}s" "fail"
    rm -f /tmp/autotest_local.out
    return 1
  fi
  rm -f /tmp/autotest_local.out

  # 2) published on the real IP
  local body
  local pub_url="http://${primary_ip}:${port}/v1/models"
  if body="$(curl --noproxy '*' -sS --max-time 5 "$pub_url" 2>/dev/null)"; then
    check_add "Published endpoint ${pub_url} responds" "ok"
    echo
    echo "Response (first 300 bytes):"
    printf '%s' "$body" | head -c 300
    echo
    echo
    if printf '%s' "$body" | grep -q '"object":"list"'; then
      check_add "Response contains OpenAI-compatible model list" "ok"
    else
      check_add "Response contains OpenAI-compatible model list" "fail"
    fi
  else
    check_add "Published endpoint ${pub_url} responds" "fail"
    return 1
  fi

  # 3) model count (informative)
  local model_count
  model_count="$(printf '%s' "$body" | grep -o '"id":' | wc -l | tr -d ' ')"
  if [[ "${model_count:-0}" -gt 0 ]]; then
    check_add "Models available on endpoint: ${model_count}" "ok"
  else
    check_add "Models available on endpoint" "fail"
  fi

  return 0
}

# ---------- model inference warm-up ----------
autotest_model_inference() {
  local port="$1"
  local model="$2"
  local max_time="${3:-60}"
  local primary_ip
  primary_ip="$(get_primary_ip)"

  if [[ "${NO_WARMUP:-0}" == "1" ]]; then
    check_add "Model '${model}' inference warm-up (skipped via --no-warmup)" "ok"
    return 0
  fi

  local url="http://${primary_ip}:${port}/v1/chat/completions"
  local payload
  payload=$(printf '{"model":"%s","messages":[{"role":"user","content":"ping"}],"max_tokens":1}' "$model")

  local body
  if body="$(curl --noproxy '*' -sS --max-time "$max_time" "$url" \
      -H "Content-Type: application/json" \
      -d "$payload" 2>/dev/null)"; then
    if printf '%s' "$body" | grep -q '"choices"'; then
      check_add "Model '${model}' responded to inference (max_tokens=1)" "ok"
    else
      check_add "Model '${model}' responded to inference (max_tokens=1)" "fail"
    fi
  else
    check_add "Model '${model}' responded to inference (max_tokens=1)" "fail"
  fi
}

# ---------- ollama-specific autotest ----------
autotest_ollama() {
  local port="$1"
  autotest_generic "$port" 15 || true
}

# ---------- interactive menu ----------
interactive_menu() {
  mapfile -t engines < <(detect_engines)
  if [[ ${#engines[@]} -eq 0 ]]; then
    echo "No engine detected (ollama, llama-server, vllm)."
    echo "Install at least one and run again."
    exit 1
  fi

  echo "Engines detected on this VM:"
  local i=1
  for e in "${engines[@]}"; do
    echo "  $i) $e"
    i=$((i+1))
  done
  read -rp "Select engine [1-${#engines[@]}]: " sel
  if ! [[ "$sel" =~ ^[0-9]+$ ]] || (( sel < 1 || sel > ${#engines[@]} )); then
    echo "Invalid selection."; exit 1
  fi
  ENGINE="${engines[$((sel-1))]}"

  case "$ENGINE" in
    ollama)
      mapfile -t models < <(ollama list 2>/dev/null | awk 'NR>1 {print $1}')
      if [[ ${#models[@]} -gt 0 ]]; then
        echo "Ollama models already downloaded:"
        local j=1
        for m in "${models[@]}"; do echo "  $j) $m"; j=$((j+1)); done
        echo "  $j) (other — will run ollama pull)"
        read -rp "Select model [1-$j]: " msel
        if [[ "$msel" =~ ^[0-9]+$ ]] && (( msel >= 1 && msel <= ${#models[@]} )); then
          MODEL="${models[$((msel-1))]}"
        else
          read -rp "Model name to download (e.g. qwen3:4b): " MODEL
        fi
      else
        read -rp "No local models. Model to download (e.g. qwen3:4b): " MODEL
      fi
      ;;
    llamacpp)
      read -rp ".gguf path or HF repo: " MODEL
      read -rp "Port [8080]: " PORT_INPUT
      PORT="${PORT_INPUT:-8080}"
      ;;
    vllm)
      read -rp "HF model or local path: " MODEL
      read -rp "Port [8000]: " PORT_INPUT
      PORT="${PORT_INPUT:-8000}"
      ;;
  esac
}

# ---------- verify-only mode ----------
# Skips all setup (systemd, restart, pull) and just runs the autotests
# against the already-running engine.
run_verify_only() {
  local engine="$1"
  local model="${2:-}"
  local port="${3:-}"

  # Defaults by engine if port not provided
  case "$engine" in
    ollama)          port="${port:-11434}" ;;
    llamacpp|llama-server) port="${port:-8080}" ;;
    vllm)            port="${port:-8000}" ;;
    *) echo "Unknown engine '${engine}' for --verify-only"; exit 1 ;;
  esac

  echo "Verify-only mode: skipping setup, testing ${engine} on port ${port} ..."
  print_vm_ips
  print_endpoints "$port"
  echo

  autotest_generic "$port" 5 || true

  if [[ -n "$model" ]]; then
    autotest_model_inference "$port" "$model" 60 || true
  fi

  print_checklist
}

# ---------- main flow ----------
if [[ -z "$ENGINE" ]]; then
  interactive_menu
fi

if [[ "$VERIFY_ONLY" == "1" ]]; then
  case "$ENGINE" in
    ollama)
      MODEL="${MODEL:-${2:-}}"
      run_verify_only "ollama" "$MODEL" "${PORT:-11434}"
      ;;
    llamacpp|llama-server)
      MODEL_ARG="${MODEL:-${2:-}}"
      PORT="${PORT:-${3:-8080}}"
      MODEL_NAME=""
      if [[ -n "$MODEL_ARG" ]]; then
        MODEL_NAME="$(basename "$MODEL_ARG")"
        MODEL_NAME="${MODEL_NAME%.gguf}"
      fi
      run_verify_only "llamacpp" "$MODEL_NAME" "$PORT"
      ;;
    vllm)
      MODEL_ARG="${MODEL:-${2:-}}"
      PORT="${PORT:-${3:-8000}}"
      run_verify_only "vllm" "$MODEL_ARG" "$PORT"
      ;;
    *)
      echo "Invalid usage."
      echo "Available engines: ollama | llamacpp | vllm | verify"
      echo "Flags: --no-warmup | --verify-only"
      exit 1
      ;;
  esac
  exit 0
fi

# ---------- normal mode (setup + autotest) ----------
case "$ENGINE" in
  ollama)
    MODEL="${MODEL:-${2:-}}"
    PORT="${PORT:-11434}"
    ensure_root
    export OLLAMA_HOST="0.0.0.0:${PORT}"

    print_vm_ips
    echo "Configuring Ollama with OLLAMA_HOST=${OLLAMA_HOST} ..."

    if command -v systemctl >/dev/null 2>&1 && systemctl list-unit-files ollama.service >/dev/null 2>&1; then
      sudo mkdir -p /etc/systemd/system/ollama.service.d
      printf "[Service]\nEnvironment=\"OLLAMA_HOST=0.0.0.0:%s\"\n" "$PORT" \
        | sudo tee /etc/systemd/system/ollama.service.d/override.conf >/dev/null
      sudo systemctl daemon-reload
      sudo systemctl restart ollama.service
      sleep 2
      check_add "Ollama systemd override applied and service restarted" "ok"
    else
      nohup ollama serve >/tmp/ollama.log 2>&1 &
      sleep 2
      check_add "Ollama started in background (no systemd unit)" "ok"
    fi

    if [[ -n "$MODEL" ]]; then
      if ollama list 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "$MODEL"; then
        echo "Model '${MODEL}' already downloaded. Skipping pull."
        check_add "Model '${MODEL}' available locally" "ok"
      else
        echo "Downloading model '${MODEL}' ..."
        if ollama pull "$MODEL"; then
          check_add "Model '${MODEL}' downloaded" "ok"
        else
          check_add "Model '${MODEL}' downloaded" "fail"
        fi
      fi
    fi

    print_endpoints "$PORT"

    echo
    echo "Running autotest of the published model..."
    autotest_ollama "$PORT" || true

    if [[ -n "${MODEL:-}" ]]; then
      autotest_model_inference "$PORT" "$MODEL" 60 || true
    fi

    print_checklist
    ;;

  llamacpp|llama-server)
    MODEL_ARG="${MODEL:-${2:-}}"
    PORT="${PORT:-${3:-8080}}"
    HOST="0.0.0.0"
    [[ -z "$MODEL_ARG" ]] && { echo "Error: provide a .gguf path or HF repo."; exit 1; }
    ensure_root
    print_vm_ips
    echo "Starting llama-server on ${HOST}:${PORT} ..."
    print_endpoints "$PORT"

    if [[ -f "$MODEL_ARG" ]]; then
      nohup llama-server -m "$MODEL_ARG" --host "$HOST" --port "$PORT" >/tmp/llamacpp.log 2>&1 &
    else
      nohup llama-server -hf "$MODEL_ARG" --host "$HOST" --port "$PORT" >/tmp/llamacpp.log 2>&1 &
    fi
    SERVER_PID=$!
    check_add "llama-server launched (PID ${SERVER_PID})" "ok"

    echo
    echo "Waiting for llama-server to become ready (up to 60s)..."
    echo "Autotesting published model..."
    autotest_generic "$PORT" 60 || true

    if [[ -n "${MODEL_ARG:-}" ]]; then
      MODEL_NAME="$(basename "$MODEL_ARG")"
      MODEL_NAME="${MODEL_NAME%.gguf}"
      autotest_model_inference "$PORT" "$MODEL_NAME" 120 || true
    fi

    print_checklist

    echo
    echo "Server is running in background (PID ${SERVER_PID}). Logs: /tmp/llamacpp.log"
    echo "Press Ctrl+C to stop and return to shell."
    wait "$SERVER_PID"
    ;;

  vllm)
    MODEL_ARG="${MODEL:-${2:-}}"
    PORT="${PORT:-${3:-8000}}"
    HOST="0.0.0.0"
    [[ -z "$MODEL_ARG" ]] && { echo "Error: provide an HF model or local path."; exit 1; }
    ensure_root
    print_vm_ips
    echo "Starting vLLM on ${HOST}:${PORT} ..."
    print_endpoints "$PORT"

    nohup vllm serve "$MODEL_ARG" --host "$HOST" --port "$PORT" >/tmp/vllm.log 2>&1 &
    SERVER_PID=$!
    check_add "vLLM launched (PID ${SERVER_PID})" "ok"

    echo
    echo "Waiting for vLLM to become ready (up to 120s)..."
    echo "Autotesting published model..."
    autotest_generic "$PORT" 120 || true

    if [[ -n "${MODEL_ARG:-}" ]]; then
      autotest_model_inference "$PORT" "$MODEL_ARG" 120 || true
    fi

    print_checklist

    echo
    echo "Server is running in background (PID ${SERVER_PID}). Logs: /tmp/vllm.log"
    echo "Press Ctrl+C to stop and return to shell."
    wait "$SERVER_PID"
    ;;

  verify)
    TARGET_IP="${2:-}"
    PORT="${3:-11434}"
    [[ -z "$TARGET_IP" ]] && { echo "Error: provide the VM IP."; exit 1; }
    verify_endpoint "$TARGET_IP" "$PORT"
    ;;

  *)
    echo "Invalid usage."
    echo "Available engines: ollama | llamacpp | vllm | verify"
    echo "Flags: --no-warmup | --verify-only"
    exit 1
    ;;
esac
