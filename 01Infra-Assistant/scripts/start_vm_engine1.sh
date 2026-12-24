#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# start_vm_engine.sh
#
# Starts (or verifies) a local LLM inference engine on a VM and exposes an
# OpenAI-compatible API endpoint.
#
# Usage:
#   ./start_vm_engine.sh                                   # interactive
#   ./start_vm_engine.sh ollama    [model]
#   ./start_vm_engine.sh llamacpp  [gguf_path_or_hf_repo] [port]
#   ./start_vm_engine.sh vllm      [hf_model] [port]
#   ./start_vm_engine.sh verify    <VM_IP> [port]
#
# Flags:
#   --no-warmup          Skip the inference warm-up (max_tokens=1)
#   --verify-only        Skip engine setup; only run autotest
#   --force-restart      Restart the engine even if it is already running
#   --engine <name>      Preselect engine: ollama | llamacpp | vllm
#   --list-running       Print running engines/models and exit
#   --wait <secs>        Autotest wait timeout (default: engine-specific)
#   --json               Emit the verification checklist as JSON
#   --stop-on-exit       Stop background server (llamacpp/vllm) on Ctrl+C
# ==============================================================================

# ---------- flag parsing ----------
NO_WARMUP="${NO_WARMUP:-0}"
VERIFY_ONLY="${VERIFY_ONLY:-0}"
FORCE_RESTART="${FORCE_RESTART:-0}"
LIST_RUNNING="${LIST_RUNNING:-0}"
JSON_OUT="${JSON_OUT:-0}"
STOP_ON_EXIT="${STOP_ON_EXIT:-0}"
WAIT_OVERRIDE="${WAIT_OVERRIDE:-}"
ENGINE_FLAG="${ENGINE_FLAG:-}"

ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-warmup)     NO_WARMUP=1; shift ;;
    --verify-only)   VERIFY_ONLY=1; shift ;;
    --force-restart) FORCE_RESTART=1; shift ;;
    --list-running)  LIST_RUNNING=1; shift ;;
    --json)          JSON_OUT=1; shift ;;
    --stop-on-exit)  STOP_ON_EXIT=1; shift ;;
    --engine)        ENGINE_FLAG="${2:-}"; shift 2 ;;
    --wait)          WAIT_OVERRIDE="${2:-}"; shift 2 ;;
    -h|--help)
      sed -n '3,30p' "$0"; exit 0 ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
set -- "${ARGS[@]}"

ENGINE="${ENGINE_FLAG:-${1:-}}"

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

port_in_use() {
  local port="$1"
  if command -v ss >/dev/null 2>&1; then
    ss -ltn "sport = :$port" 2>/dev/null | grep -q LISTEN && return 0
  elif command -v lsof >/dev/null 2>&1; then
    lsof -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1 && return 0
  elif command -v nc >/dev/null 2>&1; then
    nc -z 127.0.0.1 "$port" >/dev/null 2>&1 && return 0
  fi
  return 1
}

default_port_for() {
  case "$1" in
    ollama)   echo 11434 ;;
    llamacpp) echo 8080  ;;
    vllm)     echo 8000  ;;
    *)        echo 0     ;;
  esac
}

print_endpoints() {
  local port="$1" primary_ip
  primary_ip="$(get_primary_ip)"
  if [[ -n "$primary_ip" ]]; then
    echo "Ready. OpenAI-compatible endpoint: http://${primary_ip}:${port}/v1"
  else
    echo "Ready. OpenAI-compatible endpoint: http://<VM_IP>:${port}/v1"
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
engine_installed() {
  case "$1" in
    ollama)   command -v ollama       >/dev/null 2>&1 ;;
    llamacpp) command -v llama-server >/dev/null 2>&1 ;;
    vllm)     command -v vllm         >/dev/null 2>&1 ;;
    *)        return 1 ;;
  esac
}

detect_installed_engines() {
  local found=()
  engine_installed ollama   && found+=(ollama)
  engine_installed llamacpp && found+=(llamacpp)
  engine_installed vllm     && found+=(vllm)
  printf '%s\n' "${found[@]}"
}

# Is a given engine currently running? (service active OR process alive OR port busy)
engine_running() {
  local eng="$1" port
  port="$(default_port_for "$eng")"
  case "$eng" in
    ollama)
      # systemd?
      if command -v systemctl >/dev/null 2>&1 && \
         systemctl is-active --quiet ollama.service 2>/dev/null; then
        return 0
      fi
      # docker?
      if command -v docker >/dev/null 2>&1 && \
         docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'ollama'; then
        return 0
      fi
      # process?
      pgrep -x ollama >/dev/null 2>&1 && return 0
      ;;
    llamacpp)
      pgrep -f 'llama-server' >/dev/null 2>&1 && return 0
      ;;
    vllm)
      pgrep -f 'vllm serve' >/dev/null 2>&1 && return 0
      ;;
  esac
  # fallback: port busy → assume running
  port_in_use "$port" && return 0
  return 1
}

detect_running_engines() {
  local found=()
  for e in ollama llamacpp vllm; do
    engine_running "$e" && found+=("$e")
  done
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
CHECK_HINTS=()

check_add() {
  CHECK_ITEMS+=("$1")
  CHECK_STATUS+=("$2")   # "ok" or "fail"
  CHECK_HINTS+=("${3:-}")
}

print_checklist() {
  if [[ "$JSON_OUT" == "1" ]]; then
    local i first=1
    echo "{"
    echo "  \"checks\": ["
    for i in "${!CHECK_ITEMS[@]}"; do
      local ok=false
      [[ "${CHECK_STATUS[$i]}" == "ok" ]] && ok=true
      [[ $first -eq 0 ]] && echo ","
      first=0
      printf '    {"item": "%s", "ok": %s' "${CHECK_ITEMS[$i]}" "$ok"
      [[ -n "${CHECK_HINTS[$i]}" ]] && printf ', "hint": "%s"' "${CHECK_HINTS[$i]}"
      printf '}'
    done
    echo
    echo "  ]"
    echo "}"
    return
  fi

  echo
  echo "==================== VERIFICATION CHECKLIST ===================="
  local i
  for i in "${!CHECK_ITEMS[@]}"; do
    if [[ "${CHECK_STATUS[$i]}" == "ok" ]]; then
      printf "  [✓] %s\n" "${CHECK_ITEMS[$i]}"
    else
      printf "  [✗] %s\n" "${CHECK_ITEMS[$i]}"
      [[ -n "${CHECK_HINTS[$i]}" ]] && printf "      → %s\n" "${CHECK_HINTS[$i]}"
    fi
  done
  echo "================================================================"
}

checklist_exit_code() {
  local i
  for i in "${!CHECK_STATUS[@]}"; do
    [[ "${CHECK_STATUS[$i]}" == "fail" ]] && return 2
  done
  return 0
}

# ---------- generic autotest ----------
autotest_generic() {
  local port="$1"
  local wait_secs="${2:-30}"
  local primary_ip
  primary_ip="$(get_primary_ip)"

  if [[ -z "$primary_ip" ]]; then
    check_add "Primary IP detected" "fail" "Check 'hostname -I' output"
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
    check_add "Local endpoint ${local_url} responds within ${wait_secs}s" "fail" \
      "Check engine logs under /tmp/ or run 'systemctl status'"
    rm -f /tmp/autotest_local.out
    return 1
  fi
  rm -f /tmp/autotest_local.out

  # 2) published on the real IP — OpenAI-compatible API
  local body
  local pub_url="http://${primary_ip}:${port}/v1/models"
  if body="$(curl --noproxy '*' -sS --max-time 5 "$pub_url" 2>/dev/null)"; then
    check_add "Published endpoint ${pub_url} responds (OpenAI-compatible API)" "ok"
    echo
    echo "Response (first 300 bytes):"
    printf '%s' "$body" | head -c 300
    echo
    echo
    # validate OpenAI-compatible model list (jq > python3 > grep)
    local ok_list=0
    if command -v jq >/dev/null 2>&1; then
      printf '%s' "$body" | jq -e '.object == "list"' >/dev/null 2>&1 && ok_list=1
    elif command -v python3 >/dev/null 2>&1; then
      python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); sys.exit(0 if d.get("object")=="list" else 1)' \
        <<<"$body" >/dev/null 2>&1 && ok_list=1
    else
      printf '%s' "$body" | grep -q '"object":"list"' && ok_list=1
    fi
    if [[ $ok_list -eq 1 ]]; then
      check_add "Response contains OpenAI-compatible model list" "ok"
    else
      check_add "Response contains OpenAI-compatible model list" "fail" \
        "Expected JSON with \"object\":\"list\""
    fi
  else
    check_add "Published endpoint ${pub_url} responds (OpenAI-compatible API)" "fail" \
      "Ensure engine binds 0.0.0.0 (not 127.0.0.1) and firewall allows ${port}"
    return 1
  fi

  # 3) model count
  local model_count
  model_count="$(printf '%s' "$body" | grep -o '"id":' | wc -l | tr -d ' ')"
  if [[ "${model_count:-0}" -gt 0 ]]; then
    check_add "Models available on endpoint: ${model_count}" "ok"
  else
    check_add "Models available on endpoint" "fail" "Pull/load at least one model first"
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
      check_add "Model '${model}' responded to inference (max_tokens=1)" "fail" \
        "Model may still be loading; increase --wait"
    fi
  else
    check_add "Model '${model}' responded to inference (max_tokens=1)" "fail" \
      "Endpoint ${url} unreachable"
  fi
}

# ---------- Ollama helpers ----------
ollama_installed_models() {
  ollama list 2>/dev/null | awk 'NR>1 {print $1}' | sed '/^$/d'
}

# Returns loaded (in-memory) models from `ollama ps`
ollama_loaded_models() {
  ollama ps 2>/dev/null | awk 'NR>1 {print $1}' | sed '/^$/d'
}

ollama_is_model_loaded() {
  local m="$1"
  ollama_loaded_models | grep -qx "$m"
}

ollama_stop_model() {
  local m="$1"
  echo "Stopping Ollama model '${m}' ..."
  ollama stop "$m" 2>/dev/null || true
}

# Interactive management of already-loaded models.
# Returns the FINAL model to use on stdout (or empty to skip warm-up).
ollama_manage_loaded_models() {
  local requested="${1:-}"
  local loaded
  loaded="$(ollama_loaded_models || true)"

  if [[ -z "$loaded" ]]; then
    echo "${requested}"
    return 0
  fi

  echo
  echo "Ollama models currently loaded in memory:"
  local i=1
  local -a loaded_arr=()
  while IFS= read -r m; do
    [[ -z "$m" ]] && continue
    loaded_arr+=("$m")
    echo "  $i) $m"
    i=$((i+1))
  done <<<"$loaded"

  # If requested model is already loaded, ask what to do
  if [[ -n "$requested" ]] && printf '%s\n' "${loaded_arr[@]}" | grep -qx "$requested"; then
    echo
    echo "Model '${requested}' is ALREADY LOADED/RUNNING."
    echo "  [k] Keep it running (default)"
    echo "  [s] Stop it"
    echo "  [o] Stop it and load a different model from the downloaded list"
    read -rp "Choice [k/s/o]: " choice
    case "${choice,,}" in
      s)
        ollama_stop_model "$requested"
        echo "Model '${requested}' stopped."
        echo ""
        return 0
        ;;
      o)
        ollama_stop_model "$requested"
        local -a avail=()
        while IFS= read -r m; do [[ -n "$m" ]] && avail+=("$m"); done < <(ollama_installed_models)
        if [[ ${#avail[@]} -eq 0 ]]; then
          echo "No downloaded models available."
          return 0
        fi
        echo
        echo "Downloaded models:"
        local j=1
        for m in "${avail[@]}"; do echo "  $j) $m"; j=$((j+1)); done
        read -rp "Select model [1-${#avail[@]}]: " msel
        if [[ "$msel" =~ ^[0-9]+$ ]] && (( msel >= 1 && msel <= ${#avail[@]} )); then
          echo "${avail[$((msel-1))]}"
          return 0
        fi
        echo "Invalid selection; keeping nothing loaded."
        return 0
        ;;
      *)
        echo "${requested}"
        return 0
        ;;
    esac
  fi

  # Requested not loaded, but others are → inform
  echo
  if [[ -n "$requested" ]]; then
    echo "Requested model '${requested}' is NOT currently loaded."
  fi
  echo "Other models are loaded and may consume RAM/VRAM."
  read -rp "Stop all loaded models before continuing? [y/N]: " yn
  if [[ "${yn,,}" == "y" ]]; then
    while IFS= read -r m; do
      [[ -n "$m" ]] && ollama_stop_model "$m"
    done <<<"$loaded"
  fi
  echo "${requested}"
}

autotest_ollama() {
  local port="$1"
  autotest_generic "$port" "${WAIT_OVERRIDE:-15}" || true
}

# ---------- engine installation ----------
install_ollama() {
  echo "Installing Ollama via official installer ..."
  if curl -fsSL https://ollama.com/install.sh | sh; then
    check_add "Ollama installed" "ok"
    return 0
  else
    check_add "Ollama installed" "fail" "See https://ollama.com/download"
    return 1
  fi
}

install_llamacpp() {
  echo "llama.cpp (llama-server) is not trivially auto-installable."
  echo "Recommended: build from https://github.com/ggerganov/llama.cpp"
  echo "  git clone https://github.com/ggerganov/llama.cpp && cd llama.cpp"
  echo "  cmake -B build && cmake --build build --config Release"
  echo "  sudo cp build/bin/llama-server /usr/local/bin/"
  read -rp "Try a best-effort install via 'apt-get install -y llama.cpp'? [y/N]: " yn
  if [[ "${yn,,}" == "y" ]]; then
    if sudo apt-get update && sudo apt-get install -y llama.cpp; then
      check_add "llama.cpp installed via apt" "ok"
      return 0
    else
      check_add "llama.cpp installed via apt" "fail" "Build from source (see above)"
      return 1
    fi
  fi
  check_add "llama.cpp installed" "fail" "Install manually from GitHub"
  return 1
}

install_vllm() {
  echo "Installing vLLM via pip ..."
  if command -v pip3 >/dev/null 2>&1; then
    if pip3 install --upgrade vllm; then
      check_add "vLLM installed via pip" "ok"
      return 0
    fi
  fi
  check_add "vLLM installed via pip" "fail" "See https://docs.vllm.ai/en/latest/getting_started/installation.html"
  return 1
}

ensure_engine_installed() {
  local eng="$1"
  if engine_installed "$eng"; then
    return 0
  fi
  echo
  echo "Engine '${eng}' is NOT installed on this VM."
  read -rp "Do you want to install '${eng}' now? [y/N]: " yn
  if [[ "${yn,,}" != "y" ]]; then
    echo "Aborting: engine not installed."
    exit 1
  fi
  case "$eng" in
    ollama)   install_ollama   ;;
    llamacpp) install_llamacpp ;;
    vllm)     install_vllm     ;;
  esac
}

# ---------- interactive menu ----------
interactive_menu() {
  local -a running=()
  mapfile -t running < <(detect_running_engines)

  if [[ ${#running[@]} -gt 0 ]]; then
    echo "Detected engines already RUNNING:"
    local i=1
    for e in "${running[@]}"; do
      local port; port="$(default_port_for "$e")"
      echo "  $i) $e (port ${port})"
      i=$((i+1))
    done
    echo
    echo "  v) Verify running engine without restarting (safe)"
    echo "  r) Restart / manage engines from scratch (will interrupt inference)"
    read -rp "Choice [1-${#running[@]}/v/r]: " sel
    case "${sel,,}" in
      v)
        VERIFY_ONLY=1
        if [[ ${#running[@]} -eq 1 ]]; then
          ENGINE="${running[0]}"
        else
          read -rp "Which engine to verify [${running[*]}]: " ENGINE
        fi
        ;;
      r)
        echo "Selected: restart mode."
        ;;
      *)
        if [[ "$sel" =~ ^[0-9]+$ ]] && (( sel >= 1 && sel <= ${#running[@]} )); then
          ENGINE="${running[$((sel-1))]}"
          VERIFY_ONLY=1
        else
          echo "Invalid selection."; exit 1
        fi
        ;;
    esac
  fi

  # If ENGINE still empty, pick from the 3 engines
  if [[ -z "${ENGINE:-}" ]]; then
    echo
    echo "Available engines to start:"
    echo "  1) ollama"
    echo "  2) llamacpp"
    echo "  3) vllm"
    read -rp "Select engine [1-3]: " esel
    case "$esel" in
      1) ENGINE="ollama" ;;
      2) ENGINE="llamacpp" ;;
      3) ENGINE="vllm" ;;
      *) echo "Invalid selection."; exit 1 ;;
    esac
    ensure_engine_installed "$ENGINE"
  fi

  case "$ENGINE" in
    ollama)
      mapfile -t models < <(ollama_installed_models)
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
run_verify_only() {
  local engine="$1"
  local model="${2:-}"
  local port="${3:-}"

  case "$engine" in
    ollama)                port="${port:-11434}" ;;
    llamacpp|llama-server) port="${port:-8080}"  ;;
    vllm)                  port="${port:-8000}"  ;;
    *) echo "Unknown engine '${engine}' for --verify-only"; exit 1 ;;
  esac

  echo "Verify-only mode: skipping setup, testing ${engine} on port ${port} ..."
  print_vm_ips
  print_endpoints "$port"
  echo

  autotest_generic "$port" "${WAIT_OVERRIDE:-5}" || true

  if [[ -n "$model" ]]; then
    autotest_model_inference "$port" "$model" "${WAIT_OVERRIDE:-60}" || true
  fi

  print_checklist
  exit "$(checklist_exit_code)"
}

# ---------- --list-running ----------
run_list_running() {
  echo "Running engines:"
  local any=0
  for e in ollama llamacpp vllm; do
    if engine_running "$e"; then
      echo "  - $e (port $(default_port_for "$e"))"
      any=1
    fi
  done
  [[ $any -eq 0 ]] && echo "  (none)"
  if engine_running ollama; then
    echo
    echo "Ollama models loaded in memory:"
    local loaded
    loaded="$(ollama_loaded_models || true)"
    if [[ -n "$loaded" ]]; then
      while IFS= read -r m; do [[ -n "$m" ]] && echo "  - $m"; done <<<"$loaded"
    else
      echo "  (none)"
    fi
  fi
  exit 0
}

# ---------- main flow ----------
if [[ "$LIST_RUNNING" == "1" ]]; then
  run_list_running
fi

if [[ -z "$ENGINE" ]]; then
  interactive_menu
fi

# Verify-only path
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
      echo "Flags: --no-warmup | --verify-only | --force-restart | --list-running"
      exit 1
      ;;
  esac
  exit 0
fi

# Ensure the engine is installed before proceeding (non-interactive too)
if [[ "$ENGINE" != "verify" ]]; then
  ensure_engine_installed "$ENGINE"
fi

# ---------- normal mode (setup + autotest) ----------
case "$ENGINE" in
  ollama)
    MODEL="${MODEL:-${2:-}}"
    PORT="${PORT:-11434}"
    export
