#!/usr/bin/env bash
# rag-smoke-test.sh
# Validates that the RAG pipeline (llm + llm-ollama + llm-tools-mcp + MCP server)
# is fully wired and can actually invoke a web search tool.
#
# Exit codes:
#   0  = smoke test passed (model invoked the MCP tool)
#   1  = missing prerequisite that could not be auto-fixed
#   2  = smoke test failed (model did not invoke the tool)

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
# 1. Prerequisite checks (with real diagnostics + auto-repair)
# ─────────────────────────────────────────────────────────────
echo ""
echo "════════════════════════════════════════════════════════════"
echo "  RAG SMOKE TEST — prerequisite checks"
echo "════════════════════════════════════════════════════════════"
echo ""

# 1a. llm CLI present and actually runnable (detect + repair corruption)
if ! command -v llm &> /dev/null; then
    die "llm CLI not found. Run install-llm-guided.sh first (or: pipx install llm)."
fi

LLM_VERSION_OUT=$(llm --version 2>&1 || true)

# Detect corruption: empty output, Traceback, or any Python exception
LLM_CORRUPT=0
if [ -z "$LLM_VERSION_OUT" ]; then
    LLM_CORRUPT=1
    warn "llm --version returned empty output."
elif echo "$LLM_VERSION_OUT" | grep -Eiq "traceback|importerror|modulenotfound|error"; then
    LLM_CORRUPT=1
    warn "llm --version returned an error:"
    echo "─── llm --version (raw output) ─────────────────────────────" >&2
    echo "$LLM_VERSION_OUT" >&2
    echo "────────────────────────────────────────────────────────────" >&2
fi

if [ "$LLM_CORRUPT" -eq 1 ]; then
    # Write error to a temp file for reliable grep (multi-line vars can break pipes)
    LLM_ERR_FILE=$(mktemp)
    echo "$LLM_VERSION_OUT" > "$LLM_ERR_FILE"

    # ── Targeted fix: MCP SDK v2 incompatible with llm-tools-mcp ──
    if grep -Eiq "streamablehttp_client|ImportError.*mcp" "$LLM_ERR_FILE"; then
        warn "Detected MCP SDK version incompatibility (streamablehttp_client removed in mcp v2)."
        warn "Pinning mcp to <2 in the llm venv..."
        if pipx inject llm "mcp<2" &> /tmp/mcp_pin.log 2>&1; then
            ok "mcp pinned to <2"
        else
            warn "Failed to pin mcp. Raw output:"
            cat /tmp/mcp_pin.log >&2
        fi
        # Re-check after pin
        LLM_VERSION_OUT=$(llm --version 2>&1 || true)
        if [ -n "$LLM_VERSION_OUT" ] && ! echo "$LLM_VERSION_OUT" | grep -Eiq "traceback|importerror|modulenotfound|error"; then
            LLM_CORRUPT=0
            ok "llm repaired after mcp pin: $LLM_VERSION_OUT"
        fi
    fi

    rm -f "$LLM_ERR_FILE"

    # ── Full clean repair if still broken ──
    if [ "$LLM_CORRUPT" -eq 1 ]; then
        warn "Attempting clean repair of llm..."
        pipx uninstall llm &> /dev/null 2>&1 || true
        if ! pipx install llm &> /tmp/llm_repair.log 2>&1; then
            warn "pipx install llm failed. Raw output:"
            cat /tmp/llm_repair.log >&2
            die "Could not repair llm automatically.
   Run manually:
     pipx uninstall llm && pipx install llm
     pipx inject llm 'mcp<2'
     llm install llm-ollama
     llm install llm-tools-mcp"
        fi
        LLM_VERSION_OUT=$(llm --version 2>&1 || true)
        if [ -z "$LLM_VERSION_OUT" ] || echo "$LLM_VERSION_OUT" | grep -Eiq "traceback|importerror|modulenotfound|error"; then
            warn "llm is still broken after reinstall. Raw output:"
            echo "$LLM_VERSION_OUT" >&2
            die "Manual intervention required. Try:
     pipx uninstall llm
     rm -rf ~/.local/share/pipx/venvs/llm
     pipx install llm
     pipx inject llm 'mcp<2'
     llm install llm-ollama
     llm install llm-tools-mcp"
        fi
        ok "llm repaired: $LLM_VERSION_OUT"
    fi

    # Plugins may have been wiped by reinstall — ensure they are present
    info "Ensuring plugins are installed after repair..."
    llm install llm-ollama &> /dev/null 2>&1 \
        && ok "llm-ollama reinstalled" \
        || warn "llm-ollama reinstall failed (will retry in step 1c)."
    llm install llm-tools-mcp &> /dev/null 2>&1 \
        && ok "llm-tools-mcp reinstalled" \
        || warn "llm-tools-mcp reinstall failed (will retry in step 1e)."
else
    ok "llm CLI found: $LLM_VERSION_OUT"
fi

# 1b. Ollama service reachable (independent of llm-ollama plugin)
if ! curl -fsS --max-time 5 "$OLLAMA_URL/api/tags" &> /dev/null; then
    die "Ollama is not reachable at $OLLAMA_URL.
   Start it first:  sudo systemctl start ollama   (or: ollama serve)
   Then verify:     curl $OLLAMA_URL/api/tags"
fi
ok "Ollama service reachable at $OLLAMA_URL"

# 1c. llm-ollama plugin installed? (check plugin list, not by running a command)
PLUGINS_OUT=$(llm plugins 2>/dev/null || true)
if ! echo "$PLUGINS_OUT" | grep -qi "llm-ollama"; then
    warn "llm-ollama plugin not installed. Installing..."
    if llm install llm-ollama &> /tmp/llm_ollama_install.log 2>&1; then
        ok "llm-ollama plugin installed"
    else
        warn "llm install llm-ollama failed. Raw output:"
        cat /tmp/llm_ollama_install.log >&2
        die "Run manually: llm install llm-ollama"
    fi
else
    ok "llm-ollama plugin present"
fi

# 1d. llm-ollama actually works (capture real error, don't hide it)
OLLAMA_MODELS_OUT=$(llm ollama models 2>&1) || true
if [ -z "$OLLAMA_MODELS_OUT" ] || echo "$OLLAMA_MODELS_OUT" | grep -Eiq "error|not found|no such command|traceback"; then
    warn "llm-ollama plugin is installed but 'llm ollama models' failed."
    echo "─── llm ollama models (raw output) ─────────────────────────" >&2
    echo "$OLLAMA_MODELS_OUT" >&2
    echo "────────────────────────────────────────────────────────────" >&2
    die "Fix the above error, then re-run this script.
   Common fixes:
     llm install --upgrade llm-ollama
     export OLLAMA_HOST=$OLLAMA_URL   # if plugin looks at a different URL"
fi
ok "llm-ollama plugin works and sees Ollama models"

# 1e. llm-tools-mcp plugin
TOOLS_OUT=$(llm tools 2>/dev/null || true)
if ! echo "$TOOLS_OUT" | grep -qi "mcp"; then
    warn "llm-tools-mcp plugin not installed. Installing..."
    if llm install llm-tools-mcp &> /tmp/llm_mcp_install.log 2>&1; then
        ok "llm-tools-mcp plugin installed"
    else
        warn "llm install llm-tools-mcp failed. Raw output:"
        cat /tmp/llm_mcp_install.log >&2
        die "Run manually: llm install llm-tools-mcp"
    fi
else
    ok "llm-tools-mcp plugin present"
fi

# 1f. uvx (needed to launch most MCP servers)
if ! command -v uvx &> /dev/null; then
    warn "uvx not found. Installing uv via pipx..."
    pipx install uv &> /dev/null 2>&1 || true
    pipx ensurepath &> /dev/null 2>&1 || true
    export PATH="$HOME/.local/bin:$PATH"
    command -v uvx &> /dev/null || die "uvx still not available. Open a new shell and retry."
fi
ok "uvx available: $(uvx --version 2>/dev/null | head -n1)"

# 1g. mcp.json exists and is valid
MCP_CONFIG="$HOME/.llm-tools-mcp/mcp.json"
if [ ! -f "$MCP_CONFIG" ]; then
    die "$MCP_CONFIG not found. Run install-llm-guided.sh to configure an MCP server."
fi
ok "MCP config found: $MCP_CONFIG"

if ! python3 -c "import json,sys; d=json.load(open('$MCP_CONFIG')); sys.exit(0 if d.get('mcpServers') else 1)" 2>/dev/null; then
    die "$MCP_CONFIG is not valid JSON or has no 'mcpServers' entry."
fi
MCP_SERVERS=$(python3 -c "import json; d=json.load(open('$MCP_CONFIG')); print(','.join(d['mcpServers'].keys()))")
ok "MCP servers declared: $MCP_SERVERS"

# 1h. Validate MCP server commands & probe start
info "Validating each MCP server command can be launched..."
while IFS= read -r cmd; do
    [ -z "$cmd" ] && continue
    if command -v "$cmd" &> /dev/null; then
        ok "MCP command '$cmd' found at $(command -v "$cmd")"
    else
        die "MCP command '$cmd' not found in PATH."
    fi
done < <(python3 -c "import json; d=json.load(open('$MCP_CONFIG')); [print(v.get('command','')) for v in d['mcpServers'].values()]")

info "Probing MCP servers actually start (10s timeout each)..."
while IFS= read -r server_json; do
    [ -z "$server_json" ] && continue
    srv_name=$(echo "$server_json" | python3 -c "import json,sys; print(json.load(sys.stdin)['name'])")
    srv_cmd=$(echo "$server_json" | python3 -c "import json,sys; d=json.load(sys.stdin); print(' '.join([d['command']]+d.get('args',[])))")
    timeout 10s bash -c "$srv_cmd" &>/tmp/mcp_probe_$srv_name.log
    rc=$?
    if [ $rc -eq 0 ] || [ $rc -eq 124 ]; then
        ok "MCP '$srv_name' started (rc=$rc)"
    else
        warn "MCP '$srv_name' failed to start (rc=$rc). Output:"
        cat /tmp/mcp_probe_$srv_name.log >&2
        die "Fix the MCP server configuration/package, then re-run."
    fi
done < <(python3 -c "import json; d=json.load(open('$MCP_CONFIG')); [print(json.dumps({'name':k, **v})) for k,v in d['mcpServers'].items()]")

# ─────────────────────────────────────────────────────────────
# 2. Model selection (numbered list + ollama/ prefix)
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
    warn "No Ollama models with 'tools' capability found."
    die "Pull a tool-capable model first (e.g. ollama pull qwen2.5:3b)."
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

    if [ -z "$SEL" ]; then
        warn "No input. Please enter a number or a model tag."
        continue
    fi

    if [[ "$SEL" =~ ^[0-9]+$ ]]; then
        if [ "$SEL" -ge 1 ] && [ "$SEL" -le "${#MODEL_ARRAY[@]}" ]; then
            MODEL="ollama/${MODEL_ARRAY[$((SEL-1))]}"
            break
        else
            warn "Invalid number '$SEL'. Choose between 1 and ${#MODEL_ARRAY[@]}."
            continue
        fi
    fi

    # Otherwise treat as a tag and validate against Ollama
    NORM_SEL="${SEL#ollama/}"
    if curl -fsS "$OLLAMA_URL/api/tags" 2>/dev/null | python3 -c "
import json,sys
d = json.load(sys.stdin)
names = [m['name'] for m in d.get('models', [])]
sys.exit(0 if '$NORM_SEL' in names or '${NORM_SEL}:latest' in names else 1)
" 2>/dev/null; then
        MODEL="ollama/$NORM_SEL"
        break
    else
        warn "Model '$SEL' not found in Ollama. Try a number from the list or a valid tag."
    fi
done

ok "Selected model: $MODEL"

# Tool-calling capability warning (normalize without ollama/ prefix)
NORM_MODEL="${MODEL#ollama/}"
case "$NORM_MODEL" in
    *coder*)
        warn "$MODEL has weak native tool-calling in Ollama."
        warn "Empirical BFCL: qwen2.5-coder:3b ≈ 46% global / 0% parallel vs qwen2.5:3b-instruct ≈ 85%."
        warn "The model may ignore MCP tools and hallucinate."
        read -rp "Continue anyway? (y/N): " c
        [[ "$c" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 0; }
        ;;
    qwen2.5:3b|qwen2.5:7b|qwen3:4b|qwen3:8b|llama3.1:8b|llama3.2:3b|mistral:7b|deepseek-r1:7b|phi4-mini:3.8b|qwen3-4b-opt:latest|qwen3-8b-opt:latest|qwen2.5-3b-opt:latest|phi4-mini-3.8b-opt:latest|mistral-7b-opt:latest)
        ok "$MODEL is expected to support tool calling."
        ;;
    *)
        warn "Unknown tool-calling profile for '$MODEL'. Proceeding anyway."
        ;;
esac

# ─────────────────────────────────────────────────────────────
# 3. Smoke test: interactive tool call approval + capture output
# ─────────────────────────────────────────────────────────────
echo ""
echo "════════════════════════════════════════════════════════════"
echo "  Running RAG smoke test"
echo "════════════════════════════════════════════════════════════"
echo ""
echo "Prompt: 'What does return code -37 mean in FortiOS CLI?'"
echo "When you see 'Approve tool call? [y/N]:', type 'y' and press Enter."
echo ""

# Use single quotes to avoid nested double quotes breaking the shell
SMOKE_PROMPT='Search the web using the query: site:docs.fortinet.com CLI error codes -37. Then summarize what return code -37 means in Spanish.'

OUTPUT_FILE=$(mktemp)
RUN_CMD=$(mktemp /tmp/rag_smoke_XXXX.sh)
trap 'rm -f "$OUTPUT_FILE" "$RUN_CMD"' EXIT

# Write the command to a temporary script to completely avoid nested quote issues
cat > "$RUN_CMD" <<EOF
#!/usr/bin/env bash
llm -m "$MODEL" --ta --td -T MCP "$SMOKE_PROMPT"
EOF
chmod +x "$RUN_CMD"

# Use 'script' to allocate a pseudo-TTY so llm's approval prompt is visible and interactive,
# while 'tee' captures the full transcript to OUTPUT_FILE for the heuristic check.
set +e
if command -v script &> /dev/null; then
    script -q -e -c "$RUN_CMD" /dev/null | tee "$OUTPUT_FILE"
    LLM_EXIT=${PIPESTATUS[0]}
else
    bash "$RUN_CMD" | tee "$OUTPUT_FILE"
    LLM_EXIT=${PIPESTATUS[0]}
fi
set -e

echo ""
echo "─── llm output (captured) ──────────────────────────────────"
cat "$OUTPUT_FILE"
echo "────────────────────────────────────────────────────────────"
echo ""

if [ "$LLM_EXIT" -ne 0 ]; then
    die "llm exited with code $LLM_EXIT. See output above.
   Run manually for debugging:
     llm -m $MODEL --ta --td -T MCP '$SMOKE_PROMPT'"
fi

# Heuristic: did the model actually invoke a tool?
if grep -Eiq "tool[_ ]?call|invoking tool|mcp.*search|duckduckgo|brave|websift|free-search|Approve tool call|search\(" "$OUTPUT_FILE"; then
    ok "Smoke test PASSED — the model invoked an MCP tool."
    echo ""
    echo "Your RAG pipeline is working end-to-end."
    exit 0
else
    warn "Smoke test INCONCLUSIVE — no obvious tool-invocation marker in the output."
    warn "Possible causes:"
    warn "  • The model answered from memory (weak tool calling)."
    warn "  • llm-tools-mcp did not expose the tool (check 'llm tools')."
    warn "  • The MCP server failed to start (check 'uvx <server>' manually)."
    echo ""
    echo "Try a stronger tool-calling model (qwen2.5:3b, llama3.1:8b, qwen3:8b)"
    echo "or run manually with verbose logging:  llm -m $MODEL --ta --td -T MCP '...'"
    exit 2
fi
