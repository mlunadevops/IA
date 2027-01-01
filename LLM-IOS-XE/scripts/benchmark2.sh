cat > ~/benchmark2.sh <<'BENCH_EOF'
#!/usr/bin/env bash
# benchmark2.sh — A/B benchmark with relaxed tests + fixed orchestrator support.
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'
die()  { echo -e "${RED}❌ $*${NC}" >&2; exit 1; }
info() { echo -e "${CYAN}ℹ️  $*${NC}"; }
ok()   { echo -e "${GREEN}✅ $*${NC}"; }
warn() { echo -e "${YELLOW}⚠️  $*${NC}"; }

USE_ORCH=0
for arg in "$@"; do
    case "$arg" in
        --orchestrator)       USE_ORCH=1 ;;
        --orchestrator-fixed) USE_ORCH=2 ;;
        -h|--help)
            echo "Usage: $0 [--orchestrator|--orchestrator-fixed]"
            echo "  --orchestrator        Use ./orchestrator.py (original)"
            echo "  --orchestrator-fixed  Use ./orchestrator-fixed.py"
            exit 0 ;;
        *) die "Unknown option: $arg" ;;
    esac
done

for cmd in curl python3; do
    command -v "$cmd" >/dev/null 2>&1 || die "Missing dependency: $cmd"
done

echo -e "${CYAN}=== Remote Ollama Benchmark (v2) ===${NC}"
echo ""

read -rp "Ollama host IP [192.168.0.126]: " OLLAMA_IP
OLLAMA_IP="${OLLAMA_IP:-192.168.0.126}"
[[ "$OLLAMA_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || die "Invalid IPv4: $OLLAMA_IP"

read -rp "Ollama port [11434]: " OLLAMA_PORT
OLLAMA_PORT="${OLLAMA_PORT:-11434}"
BASE_URL="http://${OLLAMA_IP}:${OLLAMA_PORT}"

info "Checking connectivity..."
curl -fsS --max-time 5 "${BASE_URL}/api/tags" >/dev/null 2>&1 || die "Cannot reach ${BASE_URL}/api/tags."
ok "Ollama is reachable."

MODELS_JSON="$(curl -fsS "${BASE_URL}/api/tags")"
echo ""
echo -e "${CYAN}Available models:${NC}"
MODELS_LIST="$(printf '%s' "$MODELS_JSON" | python3 -c "
import json,sys
for i,m in enumerate(json.load(sys.stdin).get('models',[]),1):
    print(f\"{i}|{m['name']}|{m.get('size',0)/1024/1024/1024:.2f}\")
")"
while IFS='|' read -r idx name gb; do
    echo -e "   ${GREEN}${idx})${NC} ${name}  (${gb} GB)"
done <<< "$MODELS_LIST"
echo ""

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

MODEL_CHECK="$MODEL"
[[ "$MODEL_CHECK" == *:* ]] || MODEL_CHECK="${MODEL}:latest"

read -rp "Prompt (leave empty for test suite): " USER_PROMPT

info "Testing ${BASE_URL} with model '${MODEL}'"
case "$USE_ORCH" in
    0) info "Mode: raw" ;;
    1) info "Mode: orchestrator (original)" ;;
    2) info "Mode: orchestrator-fixed" ;;
esac

ORCH_URL="https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/LLM-IOS-XE/scripts/orchestrator.py"
if [ "$USE_ORCH" -eq 1 ]; then
    info "Downloading orchestrator.py (original)..."
    curl -fsSL "$ORCH_URL" -o ./orchestrator.py || die "Failed to download orchestrator.py"
    ok "orchestrator.py downloaded."
fi
if [ "$USE_ORCH" -eq 2 ]; then
    [ -f ./orchestrator-fixed.py ] || die "orchestrator-fixed.py not found in current dir."
    ok "Using local orchestrator-fixed.py."
fi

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
        -H "Content-Type: application/json" -d "$payload") || return 1
    end=$(date +%s%3N)
    local ms=$((end - start))
    local parsed
    parsed=$(printf '%s' "$raw" | python3 -c "
import json,sys
d=json.load(sys.stdin)
content=d['choices'][0]['message']['content'].replace('\n',' | ')
tokens=d.get('usage',{}).get('total_tokens',0)
print(f'{tokens}|{content}')
")
    echo "${ms}|${parsed}"
}

call_model_orch() {
    local prompt="$1"
    local module="$2"
    local start end
    start=$(date +%s%3N)
    local raw
    raw=$(python3 -c "
import sys, os, importlib.util
spec = importlib.util.spec_from_file_location('orch', './${module}')
orch_mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(orch_mod)
backend = orch_mod.OllamaBackend(url='${BASE_URL}', model='${MODEL}')
orch = orch_mod.Orchestrator(
    backend=backend,
    validators=[
        orch_mod.WildcardValidator(expected_cidr=24),
        orch_mod.PlaceholderValidator(),
        orch_mod.OspfRouterIdValidator(),
        orch_mod.UnrequestedConfigValidator(),
    ],
    sink=orch_mod.ConsoleSink(),
    max_retries=2,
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
    text=$(printf
