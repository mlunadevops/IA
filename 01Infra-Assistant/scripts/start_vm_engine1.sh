#!/usr/bin/env bash
# ==============================================================================
#  start_vm_engine.sh
# ==============================================================================
#
#  DESCRIPTION
#  -----------
#  Starts, verifies, and manages a local LLM inference engine on a VM and
#  exposes an OpenAI-compatible API endpoint on the VM's primary LAN IP.
#
#  Supported engines:
#    - ollama      (service or process, port 11434)
#    - llamacpp    (llama-server, port 8080)
#    - vllm        (vllm serve,   port 8000)
#
#  WHAT IT DOES
#  ------------
#    1. Detects which engines are already RUNNING using ROBUST detection:
#         - systemd service active, or
#         - known process alive with EXACT name (pgrep -x), or
#         - port busy AND /v1/models responds as an OpenAI-compatible API.
#       A busy port alone or a substring match is NOT enough (avoids false
#       positives).
#    2. If an engine is running, it DOES NOT restart it — it only verifies it
#       (safe mode; never interrupts in-flight inference).
#       Exception: if Ollama is running on loopback only, the script ASKS
#       before restarting to expose it on 0.0.0.0.
#    3. If no engine is running, asks which of the 3 engines to start.
#    4. If the chosen engine is not installed, offers to install it.
#    5. For Ollama: shows the full list of downloaded models, marks the ones
#       currently LOADED/RUNNING in green, lets the user KEEP, STOP, or SWITCH
#       to another downloaded model, and clearly states which model will be
#       PUBLISHED on the endpoint.
#    6. Runs an autotest against the published endpoint with a live progress
#       indicator:
#         - local 127.0.0.1:<port>/v1/models
#         - primary LAN IP <ip>:<port>/v1/models  (OpenAI-compatible API)
#         - validates the OpenAI-compatible JSON model list
#         - lists the models available on the endpoint
#         - optional warm-up: POST /v1/chat/completions (max_tokens=1)
#           and reports which model(s) are RUNNING.
#    7. Prints a colored VERIFICATION CHECKLIST and exits with a proper code.
#
#  USAGE
#  -----
#    ./start_vm_engine.sh                                   # interactive
#    ./start_vm_engine.sh ollama    [model]
#    ./start_vm_engine.sh llamacpp  [gguf_path_or_hf_repo] [port]
#    ./start_vm_engine.sh vllm      [hf_model] [port]
#    ./start_vm_engine.sh verify    <VM_IP> [port]
#
#  FLAGS
#  -----
#    --no-warmup          Skip the inference warm-up (max_tokens=1)
#    --verify-only        Skip engine setup; only run autotest
#    --force-restart      Restart the engine even if it is already running
#    --engine <name>      Preselect engine: ollama | llamacpp | vllm
#    --list-running       Print running engines/models and exit
#    --wait <secs>        Autotest wait timeout (default: engine-specific)
#    --json               Emit the verification checklist as JSON
#    --stop-on-exit       Stop background server (llamacpp/vllm) on Ctrl+C
#    --no-color           Disable colored output (also honored: NO_COLOR env)
#    -h, --help           Show this help
#
#  EXIT CODES
#  ----------
#    0  All checks passed
#    1  Usage / setup error (engine not installed, invalid selection, ...)
#    2  One or more verification checks failed
#
#  REQUIREMENTS
#  ------------
#    - bash 4+ (for mapfile)
#    - curl
#    - sudo (only if the engine needs root to manage systemd / ports)
#    - jq or python3 (optional; improves JSON validation)
#
#  ENVIRONMENT
#  -----------
#    NO_COLOR=1           Disable ANSI colors
#    NO_WARMUP=1          Same as --no-warmup
#    VERIFY_ONLY=1        Same as --verify-only
#    FORCE_RESTART=1      Same as --force-restart
#    WAIT_OVERRIDE=<secs> Same as --wait
#    OLLAMA_HOST          Overridden to 0.0.0.0:<port> when starting Ollama
#
# ==============================================================================

set -euo pipefail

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
    --no-color)      NO_COLOR=1; shift ;;
    --engine)        ENGINE_FLAG="${2:-}"; shift 2 ;;
    --wait)          WAIT_OVERRIDE="${2:-}"; shift 2 ;;
    -h|--help)       sed -n '3,95p' "$0"; exit 0 ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
set -- "${ARGS[@]}"

ENGINE="${ENGINE_FLAG:-${1:-}}"

# ---------- colors ----------
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  C_RESET=$'\033[0m'
  C_BOLD=$'\033[1m'
  C_DIM=$'\033[2m'
  C_RED=$'\033[31m'
  C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'
  C_BLUE=$'\033[34m'
  C_MAGENTA=$'\033[35m'
  C_CYAN=$'\033[36m'
else
  C_RESET=""; C_BOLD=""; C_DIM=""; C_RED=""; C_GREEN=""
  C_YELLOW=""; C_BLUE=""; C_MAGENTA=""; C_CYAN=""
fi

ok()   { printf '%s[✓]%s %s\n' "$C_GREEN"  "$C_RESET" "$*"; }
fail() { printf '%s[✗]%s %s\n' "$C_RED"    "$C_RESET" "$*"; }
info() { printf '%s[i]%s %s\n' "$C_CYAN"   "$C_RESET" "$*"; }
warn() { printf '%s[!]%s %s\n' "$C_YELLOW" "$C_RESET" "$*"; }
hdr()  { printf '\n%s%s== %s ==%s\n' "$C_BOLD" "$C_CYAN" "$*" "$C_RESET"; }

# ---------- progress spinner ----------
SPINNER_PID=""
start_spinner() {
  local msg="$1"
  if [[ ! -t 1 || -n "${NO_COLOR:-}" ]]; then
    info "$msg"
    return 0
  fi
  ( local chars=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏); local i=0
    while true; do
      printf '\r%s%s%s %s' "$C_CYAN" "${chars[$((i % ${#chars[@]}))]}" "$C_RESET" "$msg"
      i=$((i + 1))
      sleep 0.15
    done ) &
  SPINNER_PID=$!
}

stop_spinner() {
  if [[ -n "$SPINNER_PID" ]]; then
    kill "$SPINNER_PID" 2>/dev/null || true
    wait "$SPINNER_PID" 2>/dev/null || true
    printf '\r\033[K' 2>/dev/null || true
    SPINNER_PID=""
  fi
}

# ---------- utilities ----------
print_vm_ips() {
  local ips
  ips="$(hostname -I 2>/dev/null || true)"
  [[ -n "$ips" ]] && info "IPs detected on this VM: ${C_BOLD}${ips}${C_RESET}"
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

port_is_openai_api() {
  local port="$1"
  curl --noproxy '*' -sS --max-time 2 \
    "http://127.0.0.1:${port}/v1/models" -o /dev/null 2>/dev/null
}

ollama_listens_on_all_interfaces() {
  local port="${1:-11434}"
  if command -v ss >/dev/null 2>&1; then
    ss -ltn "sport = :$port" 2>/dev/null \
      | grep -qE '(0\.0\.0\.0|\*|\[::\]):'"$port" && return 0
  fi
  local ip; ip="$(get_primary_ip)"
  [[ -n "$ip" ]] && curl --noproxy '*' -sS --max-time 2 \
    "http://${ip}:${port}/v1/models" -o /dev/null 2>/dev/null && return 0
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
    printf '%sReady.%s OpenAI-compatible endpoint: %s%s%s\n' \
      "$C_GREEN" "$C_RESET" "$C_BOLD$C_CYAN" "http://${primary_ip}:${port}/v1" "$C_RESET"
  else
    printf '%sReady.%s OpenAI-compatible endpoint: %s%s%s\n' \
      "$C_GREEN" "$C_RESET" "$C_BOLD$C_CYAN" "http://<VM_IP>:${port}/v1" "$C_RESET"
  fi
}

verify_endpoint() {
  local target_ip="$1" port="$2" base_url="http://${target_ip}:${port}"
  info "Verifying connectivity to ${C_BOLD}${base_url}${C_RESET} ..."
  if curl --noproxy '*' -sS --max-time 5 "${base_url}/v1/models" -o /tmp/unsloth_check.out; then
    ok "${base_url}/v1/models responded successfully."
    head -c 300 /tmp/unsloth_check.out; echo ""
    rm -f /tmp/unsloth_check.out; return 0
  fi
  if curl --noproxy '*' -sS --max-time 5 "${base_url}/" -o /tmp/unsloth_check.out; then
    ok "${base_url}/ responded successfully."
    head -c 300 /tmp/unsloth_check.out; echo ""
    rm -f /tmp/unsloth_check.out; return 0
  fi
  fail "No valid response from ${base_url}."
  rm -f /tmp/unsloth_check.out; return 1
}

# ---------- engine detection (ROBUST, STRICT) ----------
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

# STRICT detection:
#   - systemd/docker active (ollama), OR
#   - process with EXACT name (pgrep -x), OR
#   - port busy AND /v1/models really answers as OpenAI API.
# A busy port alone or a substring match in cmdline is NOT enough.
engine_running() {
  local eng="$1" port
  port="$(default_port_for "$eng")"
  case "$eng" in
    ollama)
      command -v systemctl >/dev/null 2>&1 && \
        systemctl is-active --quiet ollama.service 2>/dev/null && return 0
      command -v docker >/dev/null 2>&1 && \
        docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'ollama' && return 0
      pgrep -x ollama >/dev/null 2>&1 && return 0
      ;;
    llamacpp)
      pgrep -x 'llama-server' >/dev/null 2>&1 && return 0
      ;;
    vllm)
      pgrep -x 'vllm' >/dev/null 2>&1 && return 0
      pgrep -af 'python.*-m vllm' 2>/dev/null | grep -q . && return 0
      ;;
  esac
  if port_in_use "$port" && port_is_openai_api "$port"; then
    return 0
  fi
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
  warn "This script needs root permissions to:"
  echo "    - create/update the Ollama systemd override"
  echo "    - restart the ollama service"
  echo "    - (if applicable) open ports / manage engine processes"
  echo
  info "You will be prompted for your sudo password..."
  if ! sudo -v; then
    fail "could not obtain root permissions. Aborting."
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
  CHECK_STATUS+=("$2")
  CHECK_HINTS+=("${3:-}")
}

checklist_exit_code() {
  local i
  for i in "${!CHECK_STATUS[@]}"; do
    if [[ "${CHECK_STATUS[$i]}" == "fail" ]]; then
      echo 2
      return 0
    fi
  done
  echo 0
  return 0
}

print_checklist() {
  if [[ "$JSON_OUT" == "1" ]]; then
    local i first=1
    echo "{"
    echo "  \"checks\": ["
    for i in "${!CHECK_ITEMS[@]}"; do
      local okv=false
      [[ "${CHECK_STATUS[$i]}" == "ok" ]] && okv=true
      [[ $first -eq 0 ]] && echo ","
      first=0
      printf '    {"item": "%s", "ok": %s' "${CHECK_ITEMS[$i]}" "$okv"
      [[ -n "${CHECK_HINTS[$i]}" ]] && printf ', "hint": "%s"' "${CHECK_HINTS[$i]}"
      printf '}'
    done
    echo
    echo "  ]"
    echo "}"
    return
  fi

  local pass=0 failn=0 i
  for i in "${!CHECK_STATUS[@]}"; do
    [[ "${CHECK_STATUS[$i]}" == "ok" ]] && pass=$((pass+1)) || failn=$((failn+1))
  done

  printf '\n%s%s==================== VERIFICATION CHECKLIST ====================%s\n' \
    "$C_BOLD" "$C_CYAN" "$C_RESET"
  for i in "${!CHECK_ITEMS[@]}"; do
    if [[ "${CHECK_STATUS[$i]}" == "ok" ]]; then
      printf '  %s[✓]%s %s\n' "$C_GREEN" "$C_RESET" "${CHECK_ITEMS[$i]}"
    else
      printf '  %s[✗]%s %s\n' "$C_RED"   "$C_RESET" "${CHECK_ITEMS[$i]}"
      [[ -n "${CHECK_HINTS[$i]}" ]] && \
        printf '      %s→ %s%s\n' "$C_DIM" "${CHECK_HINTS[$i]}" "$C_RESET"
    fi
  done
  printf '%s%s================================================================%s\n' \
    "$C_BOLD" "$C_CYAN" "$C_RESET"
  if [[ $failn -eq 0 ]]; then
    printf '%sResult:%s %s%d passed%s, %d failed\n' \
      "$C_BOLD" "$C_RESET" "$C_GREEN" "$pass" "$C_RESET" "$failn"
  else
    printf '%sResult:%s %d passed, %s%d failed%s\n' \
      "$C_BOLD" "$C_RESET" "$pass" "$C_RED" "$failn" "$C_RESET"
  fi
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

  local local_url="http://127.0.0.1:${port}/v1/models"
  local elapsed=0 ready=0
  start_spinner "Waiting for local endpoint ${local_url} ..."
  while (( elapsed < wait_secs )); do
    if curl --noproxy '*' -sS --max-time 2 "$local_url" -o /tmp/autotest_local.out 2>/dev/null; then
      ready=1
      break
    fi
    sleep 1
    elapsed=$((elapsed + 1))
  done
  stop_spinner

  if [[ $ready -eq 1 ]]; then
    check_add "Local endpoint ${local_url} responds (after ${elapsed}s)" "ok"
  else
    check_add "Local endpoint ${local_url} responds within ${wait_secs}s" "fail" \
      "Check engine logs under /tmp/ or run 'systemctl status'"
    rm -f /tmp/autotest_local.out
    return 1
  fi
  rm -f /tmp/autotest_local.out

  local body
  local pub_url="http://${primary_ip}:${port}/v1/models"
  start_spinner "Querying published endpoint ${pub_url} ..."
  local pub_ok=0
  if body="$(curl --noproxy '*' -sS --max-time 5 "$pub_url" 2>/dev/null)"; then
    pub_ok=1
  fi
  stop_spinner

  if [[ $pub_ok -eq 1 ]]; then
    check_add "Published endpoint ${pub_url} responds (OpenAI-compatible API)" "ok"
    printf '\n%sResponse (first 300 bytes):%s\n' "$C_DIM" "$C_RESET"
    printf '%s' "$body" | head -c 300
    printf '\n\n'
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
        'Expected JSON with "object":"list"'
    fi
  else
    check_add "Published endpoint ${pub_url} responds (OpenAI-compatible API)" "fail" \
      "Ensure engine binds 0.0.0.0 (not 127.0.0.1) and firewall allows ${port}"
    return 1
  fi

  local -a model_ids=()
  if command -v jq >/dev/null 2>&1; then
    mapfile -t model_ids < <(printf '%s' "$body" | jq -r '.data[].id' 2>/dev/null || true)
  elif command -v python3 >/dev/null 2>&1; then
    mapfile -t model_ids < <(printf '%s' "$body" | python3 -c '
import json,sys
try:
    d=json.loads(sys.stdin.read())
    for m in d.get("data", []):
        print(m.get("id",""))
except Exception:
    pass
' 2>/dev/null || true)
  else
    mapfile -t model_ids < <(printf '%s' "$body" | grep -o '"id":"[^"]*"' | sed 's/"id":"//;s/"//' || true)
  fi

  local model_count="${#model_ids[@]}"
  if [[ "$model_count" -gt 0 ]]; then
    check_add "Models available on endpoint: ${model_count}" "ok"
    printf '%sModels available on endpoint:%s\n' "$C_BOLD" "$C_RESET"
    local mid
    for mid in "${model_ids[@]}"; do
      [[ -n "$mid" ]] && printf '  %s•%s %s\n' "$C_CYAN" "$C_RESET" "$mid"
    done
    printf '\n'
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

  start_spinner "Running inference warm-up on '${model}' (max_tokens=1) ..."
  local body ok_inf=0
  if body="$(curl --noproxy '*' -sS --max-time "$max_time" "$url" \
      -H "Content-Type: application/json" \
      -d "$payload" 2>/dev/null)"; then
    if printf '%s' "$body" | grep -q '"choices"'; then
      ok_inf=1
    fi
  fi
  stop_spinner

  if [[ $ok_inf -eq 1 ]]; then
    check_add "Model '${model}' responded to inference (max_tokens=1) — ● RUNNING" "ok"
  else
    check_add "Model '${model}' responded to inference (max_tokens=1)" "fail" \
      "Model may still be loading; increase --wait"
  fi
}

# ---------- Ollama helpers (set -e safe) ----------
ollama_installed_models() {
  { ollama list 2>/dev/null || true; } | awk 'NR>1 {print $1}' | sed '/^$/d' || true
}

ollama_loaded_models() {
  { ollama ps 2>/dev/null || true; } | awk 'NR>1 {print $1}' | sed '/^$/d' || true
}

ollama_is_model_loaded() {
  local m="$1"
  ollama_loaded_models | grep -qx "$m" || return 1
}

ollama_stop_model() {
  info "Stopping Ollama model '${C_BOLD}${1}${C_RESET}' ..."
  ollama stop "$1" 2>/dev/null || true
}

ollama_print_model_list() {
  local -a installed=()
  local -a loaded=()
  mapfile -t installed < <(ollama_installed_models)
  mapfile -t loaded    < <(ollama_loaded_models)

  printf '\n%sOllama models already downloaded:%s\n' "$C_BOLD" "$C_RESET"
  local i=1 m is_loaded l
  for m in "${installed[@]}"; do
    is_loaded=0
    for l in "${loaded[@]}"; do
      [[ "$m" == "$l" ]] && is_loaded=1 && break
    done
    if [[ $is_loaded -eq 1 ]]; then
      printf '  %s%d)%s %s%s%s  %s● RUNNING%s\n' \
        "$C_GREEN$C_BOLD" "$i" "$C_RESET" "$C_GREEN" "$m" "$C_RESET" "$C_GREEN" "$C_RESET"
    else
      printf '  %s%d)%s %s%s%s\n' \
        "$C_CYAN" "$i" "$C_RESET" "$C_DIM" "$m" "$C_RESET"
    fi
    i=$((i+1))
  done
  printf '  %s%d)%s (other — will run ollama pull)\n' "$C_CYAN" "$i" "$C_RESET"
}

ollama_manage_loaded_models() {
  local requested="${1:-}"
  local loaded
  loaded="$(ollama_loaded_models || true)"

  if [[ -z "$loaded" ]]; then
    echo "${requested}"
    return 0
  fi

  printf '\n%sModels currently LOADED in Ollama memory:%s\n' "$C_BOLD" "$C_RESET"
  local i=1
  local -a loaded_arr=()
  while IFS= read -r m; do
    [[ -z "$m" ]] && continue
    loaded_arr+=("$m")
    printf '  %s%d)%s %s%s%s  %s● RUNNING%s\n' \
      "$C_GREEN$C_BOLD" "$i" "$C_RESET" "$C_GREEN" "$m" "$C_RESET" "$C_GREEN" "$C_RESET"
    i=$((i+1))
  done <<<"$loaded"

  if [[ -n "$requested" ]] && printf '%s\n' "${loaded_arr[@]}" | grep -qx "$requested"; then
    printf '\n%sModel %s%s%s is ALREADY LOADED/RUNNING.%s\n' \
      "$C_YELLOW" "$C_BOLD$C_GREEN" "$requested" "$C_YELLOW" "$C_RESET"
    echo "  [k] Keep it running (default)"
    echo "  [s] Stop it"
    echo "  [o] Stop it and load a different model from the downloaded list"
    read -rp "Choice [k/s/o]: " choice
    case "${choice,,}" in
      s)
        ollama_stop_model "$requested"
        ok "Model '${requested}' stopped."
        echo ""
        return 0
        ;;
      o)
        ollama_stop_model "$requested"
        local -a avail=()
        mapfile -t avail < <(ollama_installed_models)
        if [[ ${#avail[@]} -eq 0 ]]; then
          warn "No downloaded models available."
          return 0
        fi
        printf '\n%sDownloaded models — select the one to PUBLISH:%s\n' "$C_BOLD" "$C_RESET"
        local j=1
        for m in "${avail[@]}"; do
          printf '  %s%d)%s %s\n' "$C_CYAN" "$j" "$C_RESET" "$m"
          j=$((j+1))
        done
        read -rp "Select model [1-${#avail[@]}]: " msel
        if [[ "$msel" =~ ^[0-9]+$ ]] && (( msel >= 1 && msel <= ${#avail[@]} )); then
          echo "${avail[$((msel-1))]}"
          return 0
        fi
        warn "Invalid selection; keeping nothing loaded."
        return 0
        ;;
      *)
        echo "${requested}"
        return 0
        ;;
    esac
  fi

  printf '\n'
  if [[ -n "$requested" ]]; then
    info "Requested model '${requested}' is NOT currently loaded."
  fi
  warn "Other models are loaded and may consume RAM/VRAM."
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
  info "Installing Ollama via official installer ..."
  if curl -fsSL https://ollama.com/install.sh | sh; then
    check_add "Ollama installed" "ok"
    return 0
  else
    check_add "Ollama installed" "fail" "See https://ollama.com/download"
    return 1
  fi
}

install_llamacpp() {
  warn "llama.cpp (llama-server) is not trivially auto-installable."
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
  info "Installing vLLM via pip ..."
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
  printf '\n%sEngine %s%s%s is NOT installed on this VM.%s\n' \
    "$C_YELLOW" "$C_BOLD" "$eng" "$C_YELLOW" "$C_RESET"
  read -rp "Do you want to install '${eng}' now? [y/N]: " yn
  if [[ "${yn,,}" != "y" ]]; then
    fail "Aborting: engine not installed."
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
    hdr "DETECTED ENGINES ALREADY RUNNING"
    for e in "${running[@]}"; do
           printf '  %s[✓]%s %s%-8s%s (port %s) %s— will NOT be restarted%s\n' \
        "$C_GREEN" "$C_RESET" "$C_BOLD" "$e" "$C_RESET" \
        "$(default_port_for "$e")" "$C_DIM" "$C_RESET"
    done
    printf '\n%sThese engines are running; they will be verified in-place (no restart).%s\n' \
      "$C_DIM" "$C_RESET"

    if [[ ${#running[@]} -eq 1 ]]; then
      ENGINE="${running[0]}"
      VERIFY_ONLY=1
    else
      echo
      local i=1
      for e in "${running[@]}"; do
        printf '  %s%d)%s %s%s%s\n' "$C_CYAN" "$i" "$C_RESET" "$C_GREEN" "$e" "$C_RESET"
        i=$((i+1))
      done
      read -rp "Which running engine to verify? [1-${#running[@]}]: " sel
      if [[ "$sel" =~ ^[0-9]+$ ]] && (( sel >= 1 && sel <= ${#running[@]} )); then
        ENGINE="${running[$((sel-1))]}"
        VERIFY_ONLY=1
      else
        warn "Invalid selection; defaulting to first running engine."
        ENGINE="${running[0]}"
        VERIFY_ONLY=1
      fi
    fi
  fi

  if [[ -z "${ENGINE:-}" ]]; then
    hdr "SELECT AN ENGINE TO START"
    echo "  1) ollama"
    echo "  2) llamacpp"
    echo "  3) vllm"
    read -rp "Select engine [1-3]: " esel
    case "$esel" in
      1) ENGINE="ollama" ;;
      2) ENGINE="llamacpp" ;;
      3) ENGINE="vllm" ;;
      *) fail "Invalid selection."; exit 1 ;;
    esac
    ensure_engine_installed "$ENGINE"
  fi

  if [[ "$VERIFY_ONLY" == "1" ]]; then
    case "$ENGINE" in
      ollama)
        MODEL="${MODEL:-${2:-}}"
        PORT="${PORT:-11434}"
        if [[ -z "$MODEL" ]]; then
          local -a models=()
          mapfile -t models < <(ollama_installed_models)
          if [[ ${#models[@]} -gt 0 ]]; then
            ollama_print_model_list
            local total=$(( ${#models[@]} + 1 ))
            read -rp "Select the model to VERIFY (warm-up) [1-${total}, empty to skip]: " msel
            if [[ "$msel" =~ ^[0-9]+$ ]] && (( msel >= 1 && msel <= ${#models[@]} )); then
              MODEL="${models[$((msel-1))]}"
            fi
          fi
        fi
        ;;
      llamacpp|llama-server)
        MODEL_ARG="${MODEL:-${2:-}}"
        PORT="${PORT:-${3:-8080}}"
        if [[ -n "$MODEL_ARG" ]]; then
          MODEL="$(basename "$MODEL_ARG")"
          MODEL="${MODEL%.gguf}"
        fi
        ;;
      vllm)
        MODEL="${MODEL:-${2:-}}"
        PORT="${PORT:-${3:-8000}}"
        ;;
    esac
    return 0
  fi

  case "$ENGINE" in
    ollama)
      local -a models=()
      mapfile -t models < <(ollama_installed_models)
      if [[ ${#models[@]} -gt 0 ]]; then
        ollama_print_model_list
        local total=$(( ${#models[@]} + 1 ))
        read -rp "Select the model to PUBLISH [1-${total}]: " msel
        if [[ "$msel" =~ ^[0-9]+$ ]] && (( msel >= 1 && msel <= ${#models[@]} )); then
          MODEL="${models[$((msel-1))]}"
        else
          read -rp "Model name to download (e.g. qwen3:4b): " MODEL
        fi
      else
        warn "No local models found."
        read -rp "Model name to download (e.g. qwen3:4b): " MODEL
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
  local engine="$1" model="${2:-}" port="${3:-}"
  case "$engine" in
    ollama)                 port="${port:-11434}" ;;
    llamacpp|llama-server)  port="${port:-8080}"  ;;
    vllm)                   port="${port:-8000}"  ;;
    *) fail "Unknown engine '${engine}' for --verify-only"; exit 1 ;;
  esac

  hdr "VERIFY-ONLY MODE"
  info "Skipping setup, testing ${C_BOLD}${engine}${C_RESET} on port ${port} ..."
  print_vm_ips
  print_endpoints "$port"
  echo

  if [[ "$engine" == "ollama" && -n "$model" ]]; then
    if ollama_is_model_loaded "$model"; then
      printf '%sModel %s%s%s is currently LOADED/RUNNING in Ollama.%s\n' \
        "$C_GREEN" "$C_BOLD" "$model" "$C_GREEN" "$C_RESET"
    else
      info "Model '${model}' is downloaded but not loaded (warm-up will load it)."
    fi
    echo
    ollama_print_model_list
    echo
  fi

  autotest_generic "$port" "${WAIT_OVERRIDE:-5}" || true
  if [[ -n "$model" ]]; then
    autotest_model_inference "$port" "$model" "${WAIT_OVERRIDE:-60}" || true
  fi

  print_checklist
  local rc; rc="$(checklist_exit_code)" || rc=0
  exit "${rc:-0}"
}

# ---------- --list-running ----------
run_list_running() {
  hdr "RUNNING ENGINES"
  local any=0
  for e in ollama llamacpp vllm; do
    if engine_running "$e"; then
      printf '  %s[✓]%s %s%-8s%s port %s\n' \
        "$C_GREEN" "$C_RESET" "$C_BOLD" "$e" "$C_RESET" "$(default_port_for "$e")"
      any=1
    fi
  done
  [[ $any -eq 0 ]] && warn "No engines running."
  if engine_running ollama; then
    printf '\n%sOllama models loaded in memory:%s\n' "$C_BOLD" "$C_RESET"
    local loaded
    loaded="$(ollama_loaded_models || true)"
    if [[ -n "$loaded" ]]; then
      while IFS= read -r m; do
        [[ -n "$m" ]] && printf '  %s● RUNNING%s %s%s%s\n' \
          "$C_GREEN" "$C_RESET" "$C_GREEN" "$m" "$C_RESET"
      done <<<"$loaded"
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
      fail "Invalid usage."
      echo "Available engines: ollama | llamacpp | vllm | verify"
      echo "Flags: --no-warmup | --verify-only | --force-restart | --list-running"
      exit 1
      ;;
  esac
  exit 0
fi

if [[ "$ENGINE" != "verify" ]]; then
  ensure_engine_installed "$ENGINE"
fi

# ---------- normal mode (setup + autotest) ----------
case "$ENGINE" in
  ollama)
    MODEL="${MODEL:-${2:-}}"
    PORT="${PORT:-11434}"

    if engine_running ollama && [[ "$FORCE_RESTART" != "1" ]]; then
      if ollama_listens_on_all_interfaces "$PORT"; then
        hdr "OLLAMA IS ALREADY RUNNING (exposed on LAN)"
        ok "Skipping restart (use --force-restart to override)."
        print_vm_ips
        print_endpoints "$PORT"
        if [[ -n "$MODEL" ]]; then
          if ollama_is_model_loaded "$MODEL"; then
            printf '%sModel %s%s%s is currently LOADED/RUNNING.%s\n' \
              "$C_GREEN" "$C_BOLD" "$MODEL" "$C_GREEN" "$C_RESET"
          fi
          echo
          ollama_print_model_list
          echo
          if [[ -t 0 ]]; then
            FINAL_MODEL="$(ollama_manage_loaded_models "$MODEL")"
          else
            FINAL_MODEL="$MODEL"
          fi
          MODEL="${FINAL_MODEL:-$MODEL}"
        fi
        autotest_ollama "$PORT" || true
        if [[ -n "${MODEL:-}" ]]; then
          autotest_model_inference "$PORT" "$MODEL" "${WAIT_OVERRIDE:-60}" || true
        fi
        print_checklist
        local rc; rc="$(checklist_exit_code)" || rc=0
        exit "${rc:-0}"
      else
        warn "Ollama is running but NOT exposed on the LAN (loopback only)."
        warn "A restart is required to apply OLLAMA_HOST=0.0.0.0:${PORT}."
        read -rp "Restart Ollama now? This WILL interrupt in-flight inference. [y/N]: " yn
        if [[ "${yn,,}" != "y" ]]; then
          fail "Aborting: cannot expose Ollama without restart."
          exit 1
        fi
      fi
    fi

    ensure_root
    export OLLAMA_HOST="0.0.0.0:${PORT}"
    print_vm_ips
    info "Configuring Ollama with OLLAMA_HOST=${OLLAMA_HOST} ..."

    if command -v systemctl >/dev/null 2>&1 && \
       systemctl list-unit-files ollama.service >/dev/null 2>&1; then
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
      if ollama_installed_models | grep -qx "$MODEL"; then
        info "Model '${MODEL}' already downloaded. Skipping pull."
        check_add "Model '${MODEL}' available locally" "ok"
      else
        info "Downloading model '${MODEL}' ..."
        if ollama pull "$MODEL"; then
          check_add "Model '${MODEL}' downloaded" "ok"
        else
          check_add "Model '${MODEL}' downloaded" "fail"
        fi
      fi
    fi

    print_endpoints "$PORT"
    echo
    info "Running autotest of the published model..."
    autotest_ollama "$PORT" || true
    if [[ -n "${MODEL:-}" ]]; then
      autotest_model_inference "$PORT" "$MODEL" "${WAIT_OVERRIDE:-60}" || true
    fi

    print_checklist
    local rc; rc="$(checklist_exit_code)" || rc=0
    exit "${rc:-0}"
    ;;

  llamacpp|llama-server)
    MODEL_ARG="${MODEL:-${2:-}}"
    PORT="${PORT:-${3:-8080}}"
    HOST="0.0.0.0"
    [[ -z "$MODEL_ARG" ]] && { fail "provide a .gguf path or HF repo."; exit 1; }

    if engine_running llamacpp && [[ "$FORCE_RESTART" != "1" ]]; then
      hdr "LLAMACPP IS ALREADY RUNNING"
      ok "Skipping restart (use --force-restart to override)."
      print_vm_ips
      print_endpoints "$PORT"
      autotest_generic "$PORT" "${WAIT_OVERRIDE:-60}" || true
      MODEL_NAME="$(basename "$MODEL_ARG")"
      MODEL_NAME="${MODEL_NAME%.gguf}"
      autotest_model_inference "$PORT" "$MODEL_NAME" "${WAIT_OVERRIDE:-120}" || true
      print_checklist
      local rc; rc="$(checklist_exit_code)" || rc=0
      exit "${rc:-0}"
    fi

    ensure_root
    print_vm_ips
    info "Starting llama-server on ${HOST}:${PORT} ..."
    print_endpoints "$PORT"

    local logfile="/tmp/llamacpp-$(date +%Y%m%d-%H%M%S).log"
    if [[ -f "$MODEL_ARG" ]]; then
      nohup llama-server -m "$MODEL_ARG" --host "$HOST" --port "$PORT" >"$logfile" 2>&1 &
    else
      nohup llama-server -hf "$MODEL_ARG" --host "$HOST" --port "$PORT" >"$logfile" 2>&1 &
    fi
    SERVER_PID=$!
    check_add "llama-server launched (PID ${SERVER_PID})" "ok"

    echo
    info "Waiting for llama-server to become ready (up to 60s)..."
    autotest_generic "$PORT" "${WAIT_OVERRIDE:-60}" || true

    if [[ -n "${MODEL_ARG:-}" ]]; then
      MODEL_NAME="$(basename "$MODEL_ARG")"
      MODEL_NAME="${MODEL_NAME%.gguf}"
      autotest_model_inference "$PORT" "$MODEL_NAME" "${WAIT_OVERRIDE:-120}" || true
    fi

    print_checklist
    local rc; rc="$(checklist_exit_code)" || rc=0

    echo
    info "Server running in background (PID ${SERVER_PID}). Logs: ${logfile}"
    echo "Press Ctrl+C to stop and return to shell."
    if [[ "$STOP_ON_EXIT" == "1" ]]; then
      trap 'kill "$SERVER_PID" 2>/dev/null || true' EXIT
    fi
    wait "$SERVER_PID" || true
    exit "${rc:-0}"
    ;;

  vllm)
    MODEL_ARG="${MODEL:-${2:-}}"
    PORT="${PORT:-${3:-8000}}"
    HOST="0.0.0.0"
    [[ -z "$MODEL_ARG" ]] && { fail "provide an HF model or local path."; exit 1; }

    if engine_running vllm && [[ "$FORCE_RESTART" != "1" ]]; then
      hdr "VLLM IS ALREADY RUNNING"
      ok "Skipping restart (use --force-restart to override)."
      print_vm_ips
      print_endpoints "$PORT"
      autotest_generic "$PORT" "${WAIT_OVERRIDE:-120}" || true
      autotest_model_inference "$PORT" "$MODEL_ARG" "${WAIT_OVERRIDE:-120}" || true
      print_checklist
      local rc; rc="$(checklist_exit_code)" || rc=0
      exit "${rc:-0}"
    fi

    ensure_root
    print_vm_ips
    info "Starting vLLM on ${HOST}:${PORT} ..."
    print_endpoints "$PORT"

    local logfile="/tmp/vllm-$(date +%Y%m%d-%H%M%S).log"
    nohup vllm serve "$MODEL_ARG" --host "$HOST" --port "$PORT" >"$logfile" 2>&1 &
    SERVER_PID=$!
    check_add "vLLM launched (PID ${SERVER_PID})" "ok"

    echo
    info "Waiting for vLLM to become ready (up to 120s)..."
    autotest_generic "$PORT" "${WAIT_OVERRIDE:-120}" || true
    if [[ -n "${MODEL_ARG:-}" ]]; then
      autotest_model_inference "$PORT" "$MODEL_ARG" "${WAIT_OVERRIDE:-120}" || true
    fi

    print_checklist
    local rc; rc="$(checklist_exit_code)" || rc=0

    echo
    info "Server running in background (PID ${SERVER_PID}). Logs: ${logfile}"
    echo "Press Ctrl+C to stop and return to shell."
    if [[ "$STOP_ON_EXIT" == "1" ]]; then
      trap 'kill "$SERVER_PID" 2>/dev/null || true' EXIT
    fi
    wait "$SERVER_PID" || true
    exit "${rc:-0}"
    ;;

  verify)
    TARGET_IP="${2:-}"
    PORT="${3:-11434}"
    [[ -z "$TARGET_IP" ]] && { fail "provide the VM IP."; exit 1; }
    verify_endpoint "$TARGET_IP" "$PORT"
    ;;

  *)
    fail "Invalid usage."
    echo "Available engines: ollama | llamacpp | vllm | verify"
    echo "Flags: --no-warmup | --verify-only | --force-restart | --list-running"
    exit 1
    ;;
esac
