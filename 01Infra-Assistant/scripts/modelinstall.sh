#!/usr/bin/env bash
set -euo pipefail

echo ">>> Checking that Ollama is available..."
if ! command -v ollama &> /dev/null; then
    echo "❌ Ollama is not installed. Please run your Ollama install script first."
    exit 1
fi

# Whitelist of SLMs for 8GB RAM / CPU-only, ordered from lightest to heaviest
declare -A MODELS=(
    ["1"]="llama3.2:1b|Meta Llama 3.2 1B|~0.7GB|Ultra-light, fastest response, basic capability"
    ["2"]="qwen2.5:1.5b|Qwen2.5 1.5B|~1.0GB|Lightweight, good Chinese support"
    ["3"]="gemma3:1b|Google Gemma 3 1B|~1.0GB|Ultra-light, 128K context, multilingual"
    ["4"]="qwen2.5:3b|Qwen2.5 3B|~2.0GB|Solid overall performance, good Chinese support"
    ["5"]="phi3:mini|Microsoft Phi-3 Mini|~2.2GB|Relatively strong reasoning"
    ["6"]="gemma4:e2b|Google Gemma 4 E2B|~2.5GB|Designed for edge devices, balanced"
    ["7"]="phi3.5:mini|Microsoft Phi-3.5 Mini|~3.5GB|Outstanding reasoning and coding"
    ["8"]="phi4-mini:3.8b|Microsoft Phi-4 Mini|~3.5GB|Fallback for 8GB or less, updated version"
    ["9"]="llama3.2:3b|Meta Llama 3.2 3B|~3.5GB|CPU classic, stable and reliable"
)

echo ""
echo ">>> Recommended SLMs for your hardware (8GB RAM, i5 CPU), lightest first:"
echo ""
for key in $(echo "${!MODELS[@]}" | tr ' ' '\n' | sort -n); do
    IFS='|' read -r tag name size desc <<< "${MODELS[$key]}"
    echo "  [$key] $name"
    echo "       Tag: $tag  |  Memory: $size  |  $desc"
    echo ""
done

read -rp "Enter the number of the model to download (0 to exit): " choice

if [ "$choice" = "0" ]; then
    echo "Exiting."
    exit 0
fi

if [ -z "${MODELS[$choice]:-}" ]; then
    echo "❌ Invalid option."
    exit 1
fi

IFS='|' read -r tag name _ _ <<< "${MODELS[$choice]}"

echo ">>> Downloading $name ($tag)..."
ollama pull "$tag"

echo ""
echo "✅ Done. Run it with: ollama run $tag"
echo "   (On your i5 CPU with 8GB RAM, expect roughly 3–8 tokens/s depending on model size)"
