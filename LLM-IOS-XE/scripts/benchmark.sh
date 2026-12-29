#!/usr/bin/env bash
# test-ollama-remote.sh
# Interactive benchmark for a remote Ollama instance over the LAN.
set -euo pipefail

# ---------- Colors ----------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'

die()  { echo -e "${RED}❌ $*${NC}" >&2; exit 1; }
info() { echo -e "${CYAN}ℹ️  $*${NC}"; }
ok()   { echo -e "${GREEN}✅ $*${NC}"; }
warn() { echo -e "${YELLOW}⚠️  $*${NC}"; }

# ---------- Prerequisites ----------
for cmd in curl python3; do
    command -v "$cmd" >/dev/null 2>&1 || die "Missing dependency: $cmd"
done

# ---------- Interactive configuration ----------
echo -e "${CYAN}=== Remote Ollama Benchmark ===${NC}"
echo ""

read -rp "Ollama host IP (e.g. 192.168.0.126): " OLLAMA_IP
[ -n "$OLLAMA_IP" ] || die "IP is required."

read -rp "Ollama port [11434]: " OLLAMA_PORT
OLLAMA_PORT="${OLLAMA_PORT:-11434}"

read -rp "Model name [sentinel-nx-cfg]: " MODEL
MODEL="${MODEL:-sentinel-nx-cfg}"

read -rp "Prompt (leave empty to run the IOS-XE test suite): " USER_PROMPT

BASE_URL="http://${OLLAMA_IP}:${OLLAMA_PORT}"
info "Testing ${BASE_URL} with model '${MODEL}'"

# ---------- Connectivity check ----------
info "Checking connectivity..."
if ! curl -fsS --max-time 5 "${BASE_URL}/api/tags" >/dev/null 2>&1; then
    die "Cannot reach ${BASE_URL}/api/tags. Check IP, port, firewall, and OLLAMA_HOST=0.0.0.0."
fi
ok "Ollama is reachable."

# ---------- Verify model exists ----------
if ! curl -fsS "${BASE_URL}/api/tags" | python3 -c "
import json,sys
data=json.load(sys.stdin)
names=[m['name'] for m in data.get('models',[])]
sys.exit(0 if '${MODEL}' in names else 1)
" 2>/dev/null; then
    warn "Model '${MODEL}' not found in /api/tags. Available:"
    curl -fsS "${BASE_URL}/api/tags" | python3 -c "
import json,sys
for m in json.load(sys.stdin).get('models',[]): print('   -', m['name'])
"
    read -rp "Continue anyway? [y/N]: " cont
    [[ "$cont" =~ ^[Yy]$ ]] || exit 1
fi

# ---------- Single-call function ----------
# Returns: time_ms|tokens|response_text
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

# ---------- Mode: single prompt ----------
if [ -n "$USER_PROMPT" ]; then
    info "Running single prompt..."
    result=$(call_model "$USER_PROMPT") || die "Request failed."
    IFS='|' read -r ms tokens text <<< "$result"
    echo ""
    echo -e "${GREEN}Response:${NC} $text"
    echo -e "${CYAN}Time:${NC} ${ms} ms | ${CYAN}Tokens:${NC} ${tokens}"
    exit 0
fi

# ---------- Mode: IOS-XE test suite ----------
info "Running IOS-XE test suite (5 tests)..."
echo ""

declare -a TESTS=(
    "Configure Gi0/1 as access port in VLAN 10.|interface GigabitEthernet0/1"
    "Create a standard ACL 10 that permits 192.168.0.0/24.|0.0.0.255"
    "Configure OSPF process 1 with network 10.0.0.0/24 in area 0.|router ospf 1"
    "Configure BGP AS 65001 with neighbor 10.0.0.2 remote-as 65002.|router bgp 65001"
    "Configure DHCP pool LAN with network 192.168.10.0/24 and default-router 192.168.10.1.|ip dhcp pool LAN"
)

total_ms=0
total_tokens=0
passed=0
i=0

for t in "${TESTS[@]}"; do
    i=$((i+1))
    prompt="${t%%|*}"
    expected="${t#*|}"
    echo -e "${CYAN}[Test $i/5]${NC} $prompt"

    result=$(call_model "$prompt") || { echo "  ❌ Request failed"; continue; }
    IFS='|' read -r ms tokens text <<< "$result"

    total_ms=$((total_ms + ms))
    total_tokens=$((total_tokens + tokens))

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

avg_ms=$((total_ms / 5))
echo -e "${CYAN}=== Summary ===${NC}"
echo "Passed: ${passed}/5"
echo "Total time: ${total_ms} ms (avg ${avg_ms} ms)"
echo "Total tokens: ${total_tokens}"
