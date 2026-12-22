#!/usr/bin/env bash
# install-llm-guided.sh
# Guía interactiva para instalar llm, conectar con Ollama y elegir un MCP de búsqueda web.

set -e

# ─────────────────────────────────────────────────────────────
# 1. Instalación aislada de llm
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

sudo apt install -y python3-pip
sudo apt install -y pipx
pipx install llm
pipx ensurepath
source ~/.bashrc
llm --version

echo ""
echo "✅ llm has been installed successfully."
echo ""

# ─────────────────────────────────────────────────────────────
# 2. Conexión con Ollama
# ─────────────────────────────────────────────────────────────

echo "════════════════════════════════════════════════════════════"
echo "  STEP 2: Connect llm to Ollama"
echo "════════════════════════════════════════════════════════════"
echo ""
echo "Ollama lets you run language models locally on your machine."
echo "The 'llm-ollama' plugin connects llm to those local models,"
echo "so you can use them without sending data to the cloud."
echo ""
read -rp "Do you want to connect llm to Ollama? [y/N]: " CONNECT_OLLAMA

if [[ "$CONNECT_OLLAMA" =~ ^[Yy]$ ]]; then
    llm install llm-ollama
    echo ""
    echo "✅ llm is now connected to Ollama."
else
    echo ""
    echo "⏭️  Skipping Ollama connection."
fi
echo ""

# ─────────────────────────────────────────────────────────────
# 3. Selección de MCP de búsqueda web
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
read -rp "Enter your choice [1-5]: " MCP_CHOICE

case "$MCP_CHOICE" in
    1)
        echo ""
        echo "Installing DuckDuckGo MCP..."
        echo "This server lets the model search the web via DuckDuckGo."
        echo "No API key is required."
        echo ""
        # Instalar el plugin MCP para llm (llm-tools-mcp) y configurar duckduckgo
        llm install llm-tools-mcp
        # Crear configuración de MCP
        mkdir -p ~/.llm-tools-mcp
        cat > ~/.llm-tools-mcp/mcp.json <<'MCPJSON'
{
  "mcpServers": {
    "duckduckgo": {
      "command": "uvx",
      "args": ["duckduckgo-mcp", "serve"]
    }
  }
}
MCPJSON
        echo "✅ DuckDuckGo MCP configured."
        ;;
    2)
        echo ""
        echo "Installing Brave Search MCP..."
        echo "Brave Search requires an API key (free tier available at"
        echo "https://brave.com/search/api/)."
        echo ""
        read -rp "Enter your BRAVE_API_KEY (or leave empty to skip): " BRAVE_KEY
        if [[ -n "$BRAVE_KEY" ]]; then
            llm install llm-tools-mcp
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
            echo "✅ Brave Search MCP configured."
        else
            echo "⏭️  Skipped (no API key provided)."
        fi
        ;;
    3)
        echo ""
        echo "Installing websift MCP..."
        echo "websift is free, requires no API key, and provides"
        echo "both DuckDuckGo search and web page fetching."
        echo ""
        llm install llm-tools-mcp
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
        echo "✅ websift MCP configured."
        ;;
    4)
        echo ""
        echo "Installing free-search-mcp..."
        echo "free-search-mcp is free, requires no API key, and"
        echo "aggregates multiple search engines (DuckDuckGo, Mojeek, Bing)."
        echo ""
        llm install llm-tools-mcp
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
        echo "✅ free-search-mcp configured."
        ;;
    5)
        echo ""
        echo "⏭️  Skipping MCP setup. You can add one later."
        ;;
    *)
        echo ""
        echo "⚠️  Invalid choice. Skipping MCP setup."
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
echo "Run 'llm --help' for more options."
echo ""
