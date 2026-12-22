#!/usr/bin/env bash
# rag-smoke-test.sh
# Validates that the RAG pipeline (llm + llm-ollama + llm-tools-mcp + MCP server)
# is fully wired and can actually invoke a web search tool.
#
# Exit codes:
#   0  = smoke test passed (model invoked the MCP tool)
#   1  = missing prerequisite (llm, llm-tools-mcp, mcp.json, uvx)
#   2  = smoke test failed (model did not invoke the tool)

set -euo pipefail

# ─────────────────────────────────────────────────────────────
# Helpers
# ─────────────────────────────────────────────────────────────
die()  { echo "❌ $*" >&2; exit 1; }
warn() { echo "⚠️  $*" >&2; }
ok()   { echo "✅ $*"; }

# ─────────────────────────────────────────────────────────────
# 1. Prerequisite checks
# ─────────────────────────────────────────────────────────────
echo ""
echo "════════════════════════════════════════════════════════════"
echo "  RAG SMOKE TEST — prerequisite checks"
echo "════════════════════════════════════════════════════════════"
echo ""

# 1a. llm CLI
if ! command -v llm &> /dev/null; then
    die "llm CLI not found. Run install-llm-guided.sh first (or: pipx install llm)."
fi
ok "llm CLI found: $(llm --version 2>/dev/null | head -n1)"

# 1b. llm-ollama plugin
if ! llm ollama models &> /dev/null 2>&1; then
    die "llm-ollama plugin not installed or Ollama unreachable. Run: llm install llm-ollama"
fi
ok "llm-ollama plugin active and Ollama reachable"

# 1c. llm-tools-mcp plugin
if ! llm tools 2>/dev/null | grep -qi "mcp"; then
    die "llm-tools-mcp plugin not installed. Run: llm install llm-tools-mcp"
fi
ok "llm-tools-mcp plugin installed"

# 1d. uvx (needed to launch most MCP servers)
if ! command -v uvx &> /dev/null; then
    warn "uvx not found. Installing uv via pipx..."
    pipx install uv
    pipx ensurepath
    # Make uvx available in the current shell
    export PATH="$HOME/.local/bin:$PATH"
    command -v uvx &> /dev/null || die "uvx still not available after install. Open a new shell and retry."
fi
ok "uvx available: $(uvx --version 2>/dev/null | head -n1)"

# 1e. mcp.json
MCP_CONFIG="$HOME/.llm-tools-mcp/mcp.json"
if [ ! -f "$MCP_CONFIG" ]; then
    die "$MCP_CONFIG not found. Run install-llm-guided.sh to configure an MCP server."
fi
ok "MCP config found: $MCP_CONFIG"

# 1f. mcp.json is valid JSON and declares at least one server
if ! python3 -c "import json,sys; d=json.load(open('$MCP_CONFIG')); sys.exit(0 if d.get('mcpServers') else 1)" 2>/dev/null; then
    die "$MCP_CONFIG is not valid JSON or has no 'mcpServers' entry."
fi
MCP_SERVERS=$(python3 -c "import json; d=json.load(open('$MCP_CONFIG')); print(','.join(d['mcpServers'].keys()))")
ok "MCP servers declared: $MCP_SERVERS"

# ─────────────────────────────────────────────────────────────
# 2. Model selection (with tool-calling warning)
# ─────────────────────────────────────────────────────────────
echo ""
echo "════════════════════════════════════════════════════════════"
echo "  Model selection"
echo "════════════════════════════════════════════════════════════"
echo ""

# List installed Ollama models
echo "Installed Ollama models:"
llm ollama models 2>/dev/null || true
echo ""

read -rp "Model tag to test (e.g. qwen2.5:3b): " MODEL
MODEL=$(echo "$MODEL" | xargs)
[ -z "$MODEL" ] && die "No model provided."

# Tool-calling capability warning
case "$MODEL" in
    *coder*)
        warn "$MODEL has weak native tool-calling in Ollama."
        warn "Empirical BFCL: qwen2.5-coder:3b ≈ 46% global / 0% parallel vs qwen2.5:3b-instruct ≈ 85%."
        warn "The model may ignore MCP tools and hallucinate."
        read -rp "Continue anyway? (y/N): " c
        [[ "$c" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 0; }
        ;;
    qwen2.5:3b|qwen2.5:7b|qwen3:4b|qwen3:8b|llama3.1:8b|llama3.2:3b|mistral:7b|deepseek-r1:7b)
        ok "$MODEL is expected to support tool calling."
        ;;
    *)
        warn "Unknown tool-calling profile for '$MODEL'. Proceeding anyway."
        ;;
esac

# ─────────────────────────────────────────────────────────────
# 3. Smoke test: does the model actually invoke the MCP tool?
# ─────────────────────────────────────────────────────────────
echo ""
echo "════════════════════════════════════════════════════════════"
echo "  Running RAG smoke test"
echo "════════════════════════════════════════════════════════════"
echo ""
echo "Prompt: 'What does return code -37 mean in FortiOS CLI?'"
echo "The model should invoke the MCP search tool BEFORE answering."
echo ""

SMOKE_PROMPT="What does return code -37 mean in FortiOS CLI? Search the web before answering."

# Capture both stdout and stderr; llm prints tool-call traces to stderr in verbose mode.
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

# Heuristic: did the model actually invoke a tool?
# llm-tools-mcp logs tool invocations; we look for common markers.
if grep -Eiq "tool[_ ]?call|invoking tool|mcp.*search|duckduckgo|brave|websift|free-search" "$OUTPUT_FILE"; then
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
    echo "Try a stronger tool-calling model (qwen2.5:3b-instruct, llama3.1:8b, qwen3:8b)"
    echo "or run with verbose logging:  llm -m $MODEL --ta -T MCP --verbose \"...\""
    exit 2
fi
