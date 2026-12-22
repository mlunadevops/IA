#!/usr/bin/env bash
# rag-smoke-test.sh
# Validates that the RAG pipeline (llm + llm-ollama + llm-tools-mcp + MCP server)
# is fully wired and can actually invoke a web search tool.
#
# Exit codes:
#   0  = smoke test passed (model invoked the MCP tool)
#   1  = missing prerequisite that could not be auto-fixed
#   2  = smoke test failed (model did not invoke the tool, or MCP server is broken)

set -uo pipefail

# ─────────────────────────────────────────────────────────────
# Helpers
# ─────────────────────────────────────────────────────────────
die()  { echo "❌ $*" >&2; exit 1; }
warn() { echo "⚠️  $*" >&2; }
ok()   { echo "✅ $*"; }
info() { echo "ℹ️  $*"; }

OLLAMA_URL="${OLLAMA_HOST:-http://localhost:11434}"
OLLAMA_URL="${OLLAMA_URL%/}"

# ─────────────────────────────────────────────────────────────
# 1. Prerequisite checks
# ─────────────────────────────────────────────────────────────
echo ""
echo "════════════════════════════════════════════════════════════"
echo "  RAG SMOKE TEST — prerequisite checks"
echo "════════════════════════════════════════════════════════════"
echo ""

# 1a. llm CLI present and runnable (with auto-repair)
if ! command -v llm &> /dev/null; then
    die "llm CLI not found. Run install-llm-guided.sh first (or: pipx install llm)."
fi

LLM_VERSION_OUT=$(llm --version 2>&1 || true)
LLM_CORRUPT=0
if [ -z "$LLM_VERSION_OUT" ]; then
    LLM_CORRUPT=1
    warn "llm --version returned empty output."
elif echo "$LLM_VERSION_OUT" | grep -Eiq "traceback|importerror|modulenotfound|error"; then
    LLM_CORRUPT=1
    warn "llm --version returned an error:"
    echo "$LLM_VERSION_OUT" >&2
fi

if [ "$LLM_CORRUPT" -eq 1 ]; then
    LLM_ERR_FILE=$(mktemp)
    echo "$LLM_VERSION_OUT" > "$LLM_ERR_FILE"
    if grep -Eiq "streamablehttp_client|ImportError.*mcp" "$LLM_ERR_FILE"; then
        warn "Detected MCP SDK version incompatibility (streamablehttp_client removed in mcp v2)."
        warn "Pinning mcp to <2 in the llm venv..."
        if pipx inject llm "mcp<2" &> /tmp/mcp_pin.log 2>&1; then
            ok "mcp pinned to <2"
        else
            warn "Failed to pin mcp. Raw output:"; cat /tmp/mcp_pin.log >&2
        fi
        LLM_VERSION_OUT=$(llm --version 2>&1 || true)
        if [ -n "$LLM_VERSION_OUT" ] && ! echo "$LLM_VERSION_OUT" | grep -Eiq "traceback|importerror|modulenotfound|error"; then
            LLM_CORRUPT=0
            ok "llm repaired after mcp pin: $LLM_VERSION_OUT"
        fi
    fi
    rm -f "$LLM_ERR_FILE"

    if [ "$LLM_CORRUPT" -eq 1 ]; then
        warn "Attempting clean repair of llm..."
        pipx uninstall llm &> /dev/null 2>&1 || true
        if ! pipx install llm &> /tmp/llm_repair.log 2>&1; then
            cat /tmp/llm_repair.log >&2
            die "Could not repair llm automatically."
        fi
        LLM_VERSION_OUT=$(llm --version 2>&1 || true)
        if [ -z "$LLM_VERSION_OUT" ] || echo "$LLM_VERSION_OUT" | grep -Eiq "traceback|importerror|modulenotfound|error"; then
            echo "$LLM_VERSION_OUT" >&2
            die "Manual intervention required."
        fi
        ok "llm repaired: $LLM_VERSION_OUT"
    fi

    info "Ensuring plugins are installed after repair..."
    llm install llm-ollama &> /dev/null 2>&1 && ok "llm-ollama reinstalled" || warn "llm-ollama reinstall failed."
    llm install llm-tools-mcp &> /dev/null 2>&1 && ok "llm-tools-mcp reinstalled" || warn "llm-tools-mcp reinstall failed."
else
    ok "llm CLI found: $LLM_VERSION_OUT"
fi

# 1b. Ollama reachable
if ! curl -fsS --max-time 5 "$OLLAMA_URL/api/tags" &> /dev/null; then
    die "Ollama is not reachable at $OLLAMA_URL."
fi
ok "Ollama service reachable at $OLLAMA_URL"

# 1c. llm-ollama plugin
PLUGINS_OUT=$(llm plugins 2>/dev/null || true)
if ! echo "$PLUGINS_OUT" | grep -qi "llm-ollama"; then
    warn "llm-ollama plugin not installed. Installing..."
    if llm install llm-ollama &> /tmp/llm_ollama_install.log 2>&1; then
        ok "llm-ollama plugin installed"
    else
        cat /tmp/llm_ollama_install.log >&2
        die "Run manually: llm install llm-ollama"
    fi
else
    ok "llm-ollama plugin present"
fi

# 1d. llm-ollama works
OLLAMA_MODELS_OUT=$(llm ollama models 2>&1) || true
if [ -z "$OLLAMA_MODELS_OUT" ] || echo "$OLLAMA_MODELS_OUT" | grep -Eiq "error|not found|no such command|traceback"; then
    echo "$OLLAMA_MODELS_OUT" >&2
    die "llm-ollama plugin failed. Try: llm install --upgrade llm-ollama"
fi
ok "llm-ollama plugin works"

# 1e. llm-tools-mcp plugin
TOOLS_OUT=$(llm tools 2>/dev/null || true)
if ! echo "$TOOLS_OUT" | grep -qi "mcp"; then
    warn "llm-tools-mcp plugin not installed. Installing..."
    if llm install llm-tools-mcp &> /tmp/llm_mcp_install.log 2>&1; then
        ok "llm-tools-mcp plugin installed"
    else
        cat /tmp/llm_mcp_install.log >&2
        die "Run manually: llm install llm-tools-mcp"
    fi
else
    ok "llm-tools-mcp plugin present"
fi

# 1f. uvx
if ! command -v uvx &> /dev/null; then
    warn "uvx not found. Installing uv via pipx..."
    pipx install uv &> /dev/null 2>&1 || true
    pipx ensurepath &> /dev/null 2>&1 || true
    export PATH="$HOME/.local/bin:$PATH"
    command -v uvx &> /dev/null || die "uvx still not available."
fi
ok "uvx available: $(uvx --version 2>/dev/null | head -n1)"

# 1g. mcp.json valid
MCP_CONFIG="$HOME/.llm-tools-mcp/mcp.json"
if [ ! -f "$MCP_CONFIG" ]; then
    die "$MCP_CONFIG not found."
fi
ok "MCP config found: $MCP_CONFIG"

if ! python3 -c "import json,sys; d=json.load(open('$MCP_CONFIG')); sys.exit(0 if d.get('mcpServers') else 1)" 2>/dev/null; then
    die "$MCP_CONFIG is not valid JSON or has no 'mcpServers' entry."
fi
MCP_SERVERS=$(python3 -c "import json; d=json.load(open('$MCP_CONFIG')); print(','.join(d['mcpServers'].keys()))")
ok "MCP servers declared: $MCP_SERVERS"

# 1h. Validate each MCP server command exists and can launch (NEW)
echo ""
info "Validating each MCP server command can be launched..."
python3 - "$MCP_CONFIG" <<'PY'
import json, sys, shutil, os
cfg = json.load(open(sys.argv[1]))
servers = cfg.get("mcpServers", {})
if not servers:
    print("❌ No MCP servers in config", file=sys.stderr)
    sys.exit(1)
for name, srv in servers.items():
    cmd = srv.get("command")
    args = srv.get("args", [])
    if not cmd:
        print(f"❌ MCP '{name}': missing 'command'", file=sys.stderr)
        sys.exit(1)
    resolved = shutil.which(cmd) or shutil.which(cmd.split("/")[-1])
    if not resolved:
        print(f"❌ MCP '{name}': command '{cmd}' not found in PATH", file=sys.stderr)
        print(f"   args={args}", file=sys.stderr)
        sys.exit(1)
    print(f"✅ MCP '{name}': command '{cmd}' found at {resolved}")
PY
if [ $? -ne 0 ]; then
    die "One or more MCP server commands are not launchable. Fix $MCP_CONFIG first."
fi

# 1i. Probe each MCP server actually starts (NEW)
echo ""
info "Probing MCP servers actually start (10s timeout each)..."
MCP_PROBE_FAILED=0
while IFS=$'\t' read -r srv_name srv_cmd srv_args; do
    if [[ -z "$srv_cmd" ]]; then
        continue
    fi
    # shellcheck disable=SC2086
    timeout 10 $srv_cmd $srv_args </dev/null >/tmp/mcp_probe_"$srv_name".log 2>&1
    rc=$?
    if [ $rc -eq 124 ]; then
        ok "MCP '$srv_name' appears to start (timed out waiting for stdio, expected)"
    elif [ $rc -eq 0 ]; then
        ok "MCP '$srv_name' exited cleanly (rc=0)"
    else
        warn "MCP '$srv_name' failed to start (rc=$rc). Output:"
        cat /tmp/mcp_probe_"$srv_name".log >&2
        MCP_PROBE_FAILED=1
    fi
done < <(python3 - "$MCP_CONFIG" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
for name, srv in cfg.get("mcpServers", {}).items():
    cmd = srv.get("command", "")
    args = " ".join(srv.get("args", []))
    print(f"{name}\t{cmd}\t{args}")
PY
)

if [ "$MCP_PROBE_FAILED" -eq 1 ]; then
    die "One or more MCP servers failed to start. Fix the underlying package/command, then re-run."
fi

# ─────────────────────────────────────────────────────────────
# 2. Model selection
# ─────────────────────────────────────────────────────────────
echo ""
echo "════════════════════════════════════════════════════════════"
echo "  Model selection"
echo "════════════════════════════════════════════════════════════"
echo ""

TOOL_MODELS=$(curl -fsS "$OLLAMA_URL/api/tags" 2>/dev/null | python3 -c "
import json,sys
try:
    d = json.load(sys.stdin)
    for m in d.get('models', []):
        caps = m.get('capabilities', [])
        if 'tools' in caps:
            print(m['name'])
except Exception:
    pass
" 2>/dev/null || true)

if [ -z "$TOOL_MODELS" ]; then
    die "No Ollama models with 'tools' capability found. Pull one (e.g. ollama pull qwen2.5:3b)."
fi

echo "Installed models with tool-calling capability:"
echo ""
mapfile -t MODEL_ARRAY <<< "$TOOL_MODELS"
for i in "${!MODEL_ARRAY[@]}"; do
    printf "  [%2d] %s\n" "$((i+1))" "${MODEL_ARRAY[$i]}"
done
echo ""

while true; do
    read -rp "Select a model by number (1-${#MODEL_ARRAY[@]}) or type a tag manually: " SEL
    SEL=$(echo "$SEL" | xargs)
    [ -z "$SEL" ] && { warn "No input."; continue; }

    if [[ "$SEL" =~ ^[0-9]+$ ]]; then
        if [ "$SEL" -ge 1 ] && [ "$SEL" -le "${#MODEL_ARRAY[@]}" ]; then
            MODEL="ollama/${MODEL_ARRAY[$((SEL-1))]}"
            break
        else
            warn "Invalid number '$SEL'."; continue
        fi
    fi

    if curl -fsS "$OLLAMA_URL/api/tags" 2>/dev/null | python3 -c "
import json,sys
d = json.load(sys.stdin)
names = [m['name'] for m in d.get('models', [])]
sys.exit(0 if '$SEL' in names or '${SEL}:latest' in names else 1)
" 2>/dev/null; then
        MODEL="$SEL"
        break
    else
        warn "Model '$SEL' not found in Ollama."
    fi
done

ok "Selected model: $MODEL"

case "$MODEL" in
    *coder*)
        warn "$MODEL has weak native tool-calling in Ollama."
        read -rp "Continue anyway? (y/N): " c
        [[ "$c" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 0; }
        ;;
    qwen2.5:3b|qwen2.5:7b|qwen3:4b|qwen3:8b|llama3.1:8b|llama3.2:3b|mistral:7b|deepseek-r1:7b|phi4-mini:3.8b)
        ok "$MODEL is expected to support tool calling."
        ;;
    *)
        warn "Unknown tool-calling profile for '$MODEL'. Proceeding anyway."
        ;;
esac

# ─────────────────────────────────────────────────────────────
# 3. Smoke test
# ─────────────────────────────────────────────────────────────
echo ""
echo "════════════════════════════════════════════════════════════"
echo "  Running RAG smoke test"
echo "════════════════════════════════════════════════════════════"
echo ""
SMOKE_PROMPT="What does return code -37 mean in FortiOS CLI? Search the web before answering."

OUTPUT_FILE=$(mktemp)
trap 'rm -f "$OUTPUT_FILE"' EXIT

set +e
llm -m "$MODEL" --ta -T MCP "$SMOKE_PROMPT" > "$OUTPUT_FILE" 2>&1
LLM_EXIT=$?
set -e

echo "─── llm output ─────────────────────────────────────────────"
cat "$OUTPUT_FILE"
echo "────────────────────────────────────────────────────────────"
echo ""

if [ "$LLM_EXIT" -ne 0 ]; then
    die "llm exited with code $LLM_EXIT. See output above."
fi

# New: detect MCP connection failure explicitly as FAIL
if grep -Eiq "Failed to connect to the.*MCP server|McpError|Connection closed" "$OUTPUT_FILE"; then
    warn "Smoke test FAILED — MCP server could not be reached."
    warn "The model answered WITHOUT tools (it likely hallucinated)."
    warn "Fix the MCP server first (see steps 1h/1i), then re-run."
    exit 2
fi

# New: require a real tool-call marker (not just the search engine name)
if grep -Eiq "tool[_ ]?call|invoking tool|Called tool|tool_use|function_call|mcp.*tool" "$OUTPUT_FILE"; then
    ok "Smoke test PASSED — the model invoked an MCP tool."
    echo ""
    echo "Your RAG pipeline is working end-to-end."
    exit 0
else
    warn "Smoke test INCONCLUSIVE — no tool-invocation marker in the output."
    warn "Possible causes:"
    warn "  • The model answered from memory (weak tool calling)."
    warn "  • llm-tools-mcp did not expose the tool (check 'llm tools')."
    warn "  • The MCP server started but returned no results."
    echo ""
    echo "Try a stronger tool-calling model (qwen3:8b, llama3.1:8b) or:"
    echo "  llm -m $MODEL --ta -T MCP --verbose \"$SMOKE_PROMPT\""
    exit 2
fi

