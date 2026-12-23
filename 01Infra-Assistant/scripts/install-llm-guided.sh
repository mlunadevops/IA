#!/usr/bin/env bash
# install-llm-guided.sh
# Guía interactiva e IDEMPOTENTE para instalar llm, conectar con Ollama
# y elegir un MCP de búsqueda web.
#
# Reejecutable: si algo ya está instalado, lo detecta y no falla.
# Uso:
#   ./install-llm-guided.sh
#
# Variables de entorno opcionales:
#   FORCE_REINSTALL=1   # fuerza reinstalar llm aunque ya esté

set -euo pipefail

# ─────────────────────────────────────────────────────────────
# Helpers
# ─────────────────────────────────────────────────────────────
die()  { echo "❌ $*" >&2; exit 1; }
warn() { echo "⚠️  $*" >&2; }
ok()   { echo "✅ $*"; }
info() { echo "ℹ️  $*"; }

FORCE_REINSTALL="${FORCE_REINSTALL:-0}"

# Verificar si un comando está disponible
have() { command -v "$1" &> /dev/null; }

# Verificar si un plugin de llm está instalado
llm_plugin_installed() {
    local name="$1"
    llm plugins 2>/dev/null | grep -qi "$name"
}

# ─────────────────────────────────────────────────────────────
# 1. Instalación aislada de llm (idempotente)
# ─────────────────────────────────────────────────────────────

echo ""
echo "════════════════════════════════════════════════════════════"
echo "  STEP 1: Install llm in an isolated environment"
echo "════════════════════════════════════════════════════════════"
echo ""
echo "We are going to install 'llm' — a command-line tool for talking"
echo "to large language models directly from your terminal."
echo ""
echo "It will be installed with pipx, which keeps it isolated from"
echo "your system Python so it cannot break anything else."
echo ""
read -rp "Press Enter to continue (or Ctrl+C to cancel)..."
echo ""

# 1a. python3-pip (idempotente: apt install es idempotente)
if ! have pip3 && ! have pip; then
    info "python3-pip not found. Installing..."
    sudo apt install -y python3-pip
    ok "python3-pip installed"
else
    ok "python3-pip already installed"
fi

# 1b. pipx (idempotente)
if ! have pipx; then
    info "pipx not found. Installing..."
    sudo apt install -y pipx
    ok "pipx installed"
else
    ok "pipx already installed: $(pipx --version 2>/dev/null | head -n1)"
fi

# 1c. llm (idempotente)
if have llm && [ "$FORCE_REINSTALL" != "1" ]; then
    LLM_VER=$(llm --version 2>&1 | head -n1 || true)
    ok "llm already installed: $LLM_VER"
    info "Set FORCE_REINSTALL=1 to force reinstall."
elif have llm && [ "$FORCE_REINSTALL" = "1" ]; then
    info "FORCE_REINSTALL=1 — reinstalling llm..."
    pipx uninstall llm &> /dev/null 2>&1 || true
    pipx install llm
    ok "llm reinstalled"
else
    info "llm not found. Installing..."
    pipx install llm
    ok "llm installed"
fi

# 1d. PATH de pipx (idempotente)
pipx ensurepath &> /dev/null 2>&1 || true
export PATH="$HOME/.local/bin:$PATH"

# 1e. Verificar que llm funciona
if ! llm --version &> /dev/null; then
    die "llm is installed but not runnable. Check your PATH:
     export PATH=\"\$HOME/.local/bin:\$PATH\"
     llm --version"
fi
ok "llm is runnable: $(llm --version 2>&1 | head -n1)"
echo ""

# ─────────────────────────────────────────────────────────────
# 2. Conexión con Ollama (idempotente)
# ─────────────────────────────────────────────────────────────

echo "════════════════════════════════════════════════════════════"
echo "  STEP 2: Connect llm to Ollama"
echo "════════════════════════════════════════════════════════════"
echo ""
echo "Ollama lets you run language models locally on your machine."
echo "The 'llm-ollama' plugin connects llm to those local models,"
echo "so you can use them without sending data to the cloud."
echo ""

# 2a. Detectar si llm-ollama ya está instalado
OLLAMA_PLUGIN_PRESENT=0
if llm_plugin_installed "llm-ollama"; then
    OLLAMA_PLUGIN_PRESENT=1
    ok "llm-ollama plugin already installed"
fi

# 2b. Preguntar solo si no está instalado
if [ "$OLLAMA_PLUGIN_PRESENT" -eq 0 ]; then
    read -rp "Do you want to connect llm to Ollama? [y/N]: " CONNECT_OLLAMA
    if [[ "$CONNECT_OLLAMA" =~ ^[Yy]$ ]]; then
        info "Installing llm-ollama..."
        if llm install llm-ollama; then
            ok "llm is now connected to Ollama"
        else
            warn "llm install llm-ollama failed. You can retry manually."
        fi
    else
        info "Skipping Ollama connection."
    fi
else
    # Ya está instalado: opcionalmente verificar que funciona
    if llm ollama models &> /dev/null 2>&1; then
        ok "llm-ollama works and sees Ollama models"
    else
        warn "llm-ollama is installed but 'llm ollama models' failed."
        warn "  • Is Ollama running?  sudo systemctl start ollama"
        warn "  • Or reinstall:        llm install --upgrade llm-ollama"
    fi
fi
echo ""

# ─────────────────────────────────────────────────────────────
# 3. Selección de MCP de búsqueda web (idempotente)
# ─────────────────────────────────────────────────────────────

echo "════════════════════════════════════════════════════════════"
echo "  STEP 3: Choose a web search MCP"
echo "════════════════════════════════════════════════════════════"
echo ""
echo "An MCP (Model Context Protocol) server gives the model the"
echo "ability to search the web. Below are free options that do"
echo "NOT require an API key:"
echo ""
echo "  1) DuckDuckGo MCP          — Free, no API key, uses DuckDuckGo"
echo "  2) Brave Search MCP        — Free tier available, requires API key"
echo "  3) websift MCP             — Free, no API key, DuckDuckGo + page fetch"
echo "  4) free-search-mcp         — Free, no API key, multi-engine"
echo "  5) Skip for now"
echo ""

# 3a. Detectar si ya hay un mcp.json configurado
MCP_CONFIG="$HOME/.llm-tools-mcp/mcp.json"
MCP_EXISTING=""
if [ -f "$MCP_CONFIG" ]; then
    MCP_EXISTING=$(python3 -c "
import json,sys
try:
    d = json.load(open('$MCP_CONFIG'))
    print(','.join(d.get('mcpServers', {}).keys()))
except Exception:
    print('')
" 2>/dev/null || true)
    if [ -n "$MCP_EXISTING" ]; then
        ok "Existing MCP config found: $MCP_EXISTING"
        info "You can keep it by choosing 5 (Skip), or replace it."
    fi
fi

read -rp "Enter your choice [1-5]: " MCP_CHOICE

# 3b. Plugin llm-tools-mcp (idempotente, solo si se va a configurar un MCP)
if [ "$MCP_CHOICE" != "5" ] && [ "$MCP_CHOICE" =~ ^[1-4]$ ]; then
    if llm_plugin_installed "llm-tools-mcp"; then
        ok "llm-tools-mcp plugin already installed"
    else
        info "Installing llm-tools-mcp..."
        llm install llm-tools-mcp
        ok "llm-tools-mcp installed"
    fi
fi

case "$MCP_CHOICE" in
    1)
        echo ""
        echo "Configuring DuckDuckGo MCP..."
        echo "This server lets the model search the web via DuckDuckGo."
        echo "No API key is required."
        echo ""
        mkdir -p ~/.llm-tools-mcp
        cat > ~/.llm-tools-mcp/mcp.json <<'MCPJSON'
{
  "mcpServers": {
    "duckduckgo": {
      "command": "uvx",
      "args": ["duckduckgo-mcp-server"]
    }
  }
}
MCPJSON
        ok "DuckDuckGo MCP configured"
        ;;
    2)
        echo ""
        echo "Configuring Brave Search MCP..."
        echo "Brave Search requires an API key (free tier available at"
        echo "https://brave.com/search/api/)."
        echo ""
        read -rp "Enter your BRAVE_API_KEY (or leave empty to skip): " BRAVE_KEY
        if [[ -n "$BRAVE_KEY" ]]; then
            mkdir -p ~/.llm-tools-mcp
            cat > ~/.llm-tools-mcp/mcp.json <<MCPJSON
{
  "mcpServers": {
    "brave-search": {
      "command": "uvx",
      "args": ["brave-api-mcp"],
      "env": {
        "BRAVE_API_KEY": "${BRAVE_KEY}"
      }
    }
  }
}
MCPJSON
            ok "Brave Search MCP configured"
        else
            info "Skipped (no API key provided)."
        fi
        ;;
    3)
        echo ""
        echo "Configuring websift MCP..."
        echo "websift is free, requires no API key, and provides"
        echo "both DuckDuckGo search and web page fetching."
        echo ""
        mkdir -p ~/.llm-tools-mcp
        cat > ~/.llm-tools-mcp/mcp.json <<'MCPJSON'
{
  "mcpServers": {
    "websift": {
      "command": "uvx",
      "args": ["websift"]
    }
  }
}
MCPJSON
        ok "websift MCP configured"
        ;;
    4)
        echo ""
        echo "Configuring free-search-mcp..."
        echo "free-search-mcp is free, requires no API key, and"
        echo "aggregates multiple search engines (DuckDuckGo, Mojeek, Bing)."
        echo ""
        mkdir -p ~/.llm-tools-mcp
        cat > ~/.llm-tools-mcp/mcp.json <<'MCPJSON'
{
  "mcpServers": {
    "free-search": {
      "command": "uvx",
      "args": ["free-search-mcp"]
    }
  }
}
MCPJSON
        ok "free-search-mcp configured"
        ;;
    5)
        echo ""
        info "Skipping MCP setup. Existing config (if any) kept."
        ;;
    *)
        echo ""
        warn "Invalid choice. Skipping MCP setup."
        ;;
esac

# ─────────────────────────────────────────────────────────────
# 4. Resumen final
# ─────────────────────────────────────────────────────────────

echo ""
echo "════════════════════════════════════════════════════════════"
echo "  DONE"
echo "════════════════════════════════════════════════════════════"
echo ""
echo "You can now use llm from your terminal. Examples:"
echo ""
echo "  llm -m qwen2.5:3b 'What is the capital of France?'"
echo "  llm -m llama3.2:latest 'Explain quantum computing'"
echo ""
echo "If you configured an MCP, you can activate its tools with:"
echo "  llm --ta -T MCP 'search for FortiOS return code -37'"
echo ""
echo "Verify the full RAG pipeline with:"
echo "  ./rag-smoke-test.sh"
echo ""
echo "Run 'llm --help' for more options."
echo ""
