#!/usr/bin/env bash
# benchmark.sh
# Interactive benchmark for a remote Ollama instance over the LAN.
# Supports raw mode (default) and --orchestrator mode (uses orchestrator.py).
set -euo pipefail

# ---------- Colors ----------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'

die()  { echo -e "${RED}❌ $*${NC}" >&2; exit 1; }
info() { echo -e "${CYAN}ℹ️  $*${NC}"; }
ok()   { echo -e "${GREEN}✅ $*${NC}"; }
warn() { echo -e "${YELLOW}⚠️  $*${NC}"; }

# ---------- Args ----------
USE_ORCHESTRATOR=0
for arg in "$@"; do
    case "$arg" in
        --orchestrator) USE_ORCHESTRATOR=1 ;;
        -h|--help)
            echo "Usage: $0 [--orchestrator]"
            echo "  --orchestrator  Use orchestrator.py (strip_thought + validators + re-prompt)"
            exit 0 ;;
        *) die "Unknown option: $arg" ;;
    esac
done

# ---------- Prerequisites ----------
for cmd in curl python3; do
    command -v "$cmd" >/dev/null 2>&1 || die "Missing dependency: $cmd"
done

# ---------- Interactive configuration ----------
echo -e "${CYAN}=== Remote Ollama Benchmark ===${NC}"
echo ""

read -rp "Ollama host IP [192.168.0.126]: " OLLAMA_IP
OLLAMA_IP="${OLLAMA_IP:-192.168.0.126}"

if ! [[ "$OLLAMA_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
    die "Invalid IPv4 address: '$OLLAMA_IP'"
fi

read -rp "Ollama port [11434]: " OLLAMA_PORT
OLLAMA_PORT="${OLLAMA_PORT:-11434}"

BASE_URL="http://${OLLAMA_IP}:${OLLAMA_PORT}"

# ---------- Connectivity check ----------
info "Checking connectivity..."
if ! curl -fsS --max-time 5 "${BASE_URL}/api/tags" >/dev/null 2>&1; then
    die "Cannot reach ${BASE_URL}/api/tags. Check IP, port, firewall, and OLLAMA_HOST=0.0.0.0."
fi
ok "Ollama is reachable."

# ---------- List available models (numbered) ----------
MODELS_JSON="$(curl -fsS "${BASE_URL}/api/tags")"
echo ""
echo -e "${CYAN}Available models on ${BASE_URL}:${NC}"
MODELS_LIST="$(printf '%s' "$MODELS_JSON" | python3 -c "
import json,sys
data=json.load(sys.stdin)
models=data.get('models',[])
for i,m in enumerate(models,1):
    name=m.get('name','?')
    size=m.get('size',0)
    gb=size/1024/1024/1024 if size else 0
    print(f'{i}|{name}|{gb:.2f}')
")"

if [ -z "$MODELS_LIST" ]; then
    die "No models found on ${BASE_URL}."
fi

while IFS='|' read -r idx name gb; do
    echo -e "   ${GREEN}${idx})${NC} ${name}  (${gb} GB)"
done <<< "$MODELS_LIST"
echo ""

# ---------- Model selection by number ----------
read -rp "Select model number [1] (or type a name): " MODEL_SEL
MODEL_SEL="${MODEL_SEL:-1}"

if [[ "$MODEL_SEL" =~ ^[0-9]+$ ]]; then
    MODEL="$(while IFS='|' read -r idx name gb; do
        [ "$idx" = "$MODEL_SEL" ] && echo "$name" && break
    done <<< "$MODELS_LIST")"
    [ -n "$MODEL" ] || die "Invalid model number: $MODEL_SEL"
else
    MODEL="$MODEL_SEL"
fi

MODEL_CHECK="${MODEL}"
[[ "$MODEL_CHECK" == *:* ]] || MODEL_CHECK="${MODEL}:latest"

if ! printf '%s' "$MODELS_JSON" | python3 -c "
import json,sys
data=json.load(sys.stdin)
names=[m['name'] for m in data.get('models',[])]
sys.exit(0 if '${MODEL_CHECK}' in names or '${MODEL}' in names else 1)
" 2>/dev/null; then
    warn "Model '${MODEL}' not found in /api/tags."
    read -rp "Continue anyway? [y/N]: " cont
    [[ "$cont" =~ ^[Yy]$ ]] || exit 1
fi

read -rp "Prompt (leave empty to run the IOS-XE test suite): " USER_PROMPT

info "Testing ${BASE_URL} with model '${MODEL}'"
if [ "$USE_ORCHESTRATOR" -eq 1 ]; then
    info "Mode: orchestrator (strip_thought + validators + re-prompt)"
else
    info "Mode: raw (direct Ollama call)"
fi

# ---------- Ensure orchestrator.py is available (if needed) ----------
ORCH_URL="https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/LLM-IOS-XE/scripts/orchestrator.py"
ORCH_FILE="./orchestrator.py"

if [ "$USE_ORCHESTRATOR" -eq 1 ]; then
    info "Downloading latest orchestrator.py from GitHub..."
    curl -fsSL "$ORCH_URL" -o "$ORCH_FILE" || die "Failed to download orchestrator.py"
    ok "orchestrator.py downloaded to ${ORCH_FILE}."
fi

# ---------- Single-call function (raw) ----------
call_model() {
    local prompt="$1"
    local payload
    payload=$(python3 -c "
import json,sys
print(json.dumps({
    'model': sys.argv[1],
    'messages': [{'role':'user','content': sys.argv[2]}],
    'temperature': 0,
    'max_tokens': 200,
    'stream': False
}))
" "$MODEL" "$prompt")

    local start end
    start=$(date +%s%3N)
    local raw
    raw=$(curl -fsS --max-time 180 -X POST "${BASE_URL}/v1/chat/completions" \
        -H "Content-Type: application/json" \
        -d "$payload") || return 1
    end=$(date +%s%3N)

    local ms=$((end - start))
    local parsed
    parsed=$(printf '%s' "$raw" | python3 -c "
import json,sys
d=json.load(sys.stdin)
content=d['choices'][0]['message']['content']
content=content.replace('\n',' | ')
tokens=d.get('usage',{}).get('total_tokens',0)
print(f'{tokens}|{content}')
")
    local tokens="${parsed%%|*}"
    local text="${parsed#*|}"
    echo "${ms}|${tokens}|${text}"
}

# ---------- Single-call function (orchestrator) ----------
call_model_orch() {
    local prompt="$1"
    local start end
    start=$(date +%s%3N)
    local raw
    raw=$(python3 -c "
import sys, os
sys.path.insert(0, '.')
os.environ['OLLAMA_URL'] = '${BASE_URL}'
os.environ['OLLAMA_MODEL'] = '${MODEL}'
from orchestrator import (
    Orchestrator, OllamaBackend, WildcardValidator,
    PlaceholderValidator, OspfRouterIdValidator, UnrequestedConfigValidator,
    ConsoleSink
)
backend = OllamaBackend(url='${BASE_URL}', model='${MODEL}')
orch = Orchestrator(
    backend=backend,
    validators=[
        WildcardValidator(expected_cidr=24),
        PlaceholderValidator(),
        OspfRouterIdValidator(),
        UnrequestedConfigValidator(),
    ],
    sink=ConsoleSink(),
    max_retries=1,
)
result = orch.run(sys.argv[1], max_tokens=200)
print('---RESULT---')
print(result)
print('---TOKENS---')
print(orch.last_tokens)
" "$prompt") || return 1
    end=$(date +%s%3N)

    local ms=$((end - start))
    local text tokens
    text=$(printf '%s' "$raw" | sed -n '/^---RESULT---$/,/^---TOKENS---$/p' | sed '1d;$d' | tr '\n' ' | ')
    tokens=$(printf '%s' "$raw" | sed -n '/^---TOKENS---$/,$p' | tail -n +2 | tr -d '[:space:]')
    [ -n "$tokens" ] || tokens="n/a"
    echo "${ms}|${tokens}|${text}"
}

# ---------- Mode: single prompt ----------
if [ -n "$USER_PROMPT" ]; then
    info "Running single prompt..."
    if [ "$USE_ORCHESTRATOR" -eq 1 ]; then
        result=$(call_model_orch "$USER_PROMPT") || die "Request failed."
    else
        result=$(call_model "$USER_PROMPT") || die "Request failed."
    fi
    IFS='|' read -r ms tokens text <<< "$result"
    echo ""
    echo -e "${GREEN}Response:${NC} $text"
    echo -e "${CYAN}Time:${NC} ${ms} ms | ${CYAN}Tokens:${NC} ${tokens}"
    exit 0
fi

# ---------- Mode: IOS-XE test suite (10 tests) ----------
info "Running IOS-XE test suite (10 tests: 5 basic + 5 complex)..."
echo ""

declare -a TESTS=(
    # --- Basic (5) ---
    "Configure Gi0/1 as access port in VLAN 10.|interface GigabitEthernet0/1"
    "Create a standard ACL 10 that permits 192.168.0.0/24.|0.0.0.255"
    "Configure OSPF process 1 with network 10.0.0.0/24 in area 0.|router ospf 1"
    "Configure BGP AS 65001 with neighbor 10.0.0.2 remote-as 65002.|router bgp 65001"
    "Configure DHCP pool LAN with network 192.168.10.0/24 and default-router 192.168.10.1.|ip dhcp pool LAN"

    # --- Complex (5) ---
    "Create an extended ACL 100 that permits TCP from 192.168.0.0/24 to 10.0.0.0/24 on port 80 and denies all other traffic.|permit tcp 192.168.0.0 0.0.0.255 10.0.0.0 0.0.0.255 eq 80"
    "Configure dynamic NAT with ACL 1 permitting 192.168.10.0/24 and overload on GigabitEthernet0/0 using pool NAT_POOL 203.0.113.1 to 203.0.113.10.|ip nat inside source list"
    "Configure HSRP group 10 on GigabitEthernet0/0/0 with virtual IP 10.0.0.254, priority 110, preempt, and track interface GigabitEthernet0/0/1 decrement 20.|standby 10 track GigabitEthernet0/0/1"
    "Configure EIGRP AS 100 with network 10.0.0.0/24 and 192.168.0.0/24, passive interface on GigabitEthernet0/0/1, and MD5 authentication key 1 with password 'secret' on GigabitEthernet0/0/0.|key chain"
    "Configure SSH with domain-name example.com, RSA key 2048, user admin privilege 15 secret 'Cisco123!', and vty 0 4 with login local and transport input ssh.|ip domain-name example.com"
)

TOTAL=${#TESTS[@]}
total_ms=0
total_tokens=0
passed=0
i=0

for t in "${TESTS[@]}"; do
    i=$((i+1))
    prompt="${t%%|*}"
    expected="${t#*|}"
    echo -e "${CYAN}[Test $i/$TOTAL]${NC} $prompt"

    if [ "$USE_ORCHESTRATOR" -eq 1 ]; then
        result=$(call_model_orch "$prompt") || { echo "  ❌ Request failed"; continue; }
    else
        result=$(call_model "$prompt") || { echo "  ❌ Request failed"; continue; }
    fi
    IFS='|' read -r ms tokens text <<< "$result"

    total_ms=$((total_ms + ms))
    if [[ "$tokens" =~ ^[0-9]+$ ]]; then
        total_tokens=$((total_tokens + tokens))
    fi

    if printf '%s' "$text" | grep -qF "$expected"; then
        passed=$((passed+1))
        echo -e "  ${GREEN}✅ PASS${NC} (${ms} ms, ${tokens} tokens)"
    else
        echo -e "  ${YELLOW}⚠️  REVIEW${NC} (${ms} ms, ${tokens} tokens)"
        echo "  Expected: $expected"
    fi
    echo "  Response: $text"
    echo ""
done

avg_ms=$((total_ms / TOTAL))
echo -e "${CYAN}=== Summary ===${NC}"
echo "Passed: ${passed}/${TOTAL}"
echo "Total time: ${total_ms} ms (avg ${avg_ms} ms)"
echo "Total tokens: ${total_tokens}"
