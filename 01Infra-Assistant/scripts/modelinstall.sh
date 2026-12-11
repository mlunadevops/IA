#!/usr/bin/env bash
set -euo pipefail

echo ">>> Checking that Ollama is available..."
if ! command -v ollama &> /dev/null; then
    echo "❌ Ollama is not installed. Please run your Ollama install script first."
    exit 1
fi

# ---------------------------------------------------------------
# Detect hardware: CPU model, cores, architecture and RAM
# ---------------------------------------------------------------
echo ""
echo ">>> Detecting hardware..."

CPU_MODEL=$(grep -m1 -oP '(?<=model name\t: ).*' /proc/cpuinfo 2>/dev/null || echo "Unknown")
CPU_CORES=$(nproc 2>/dev/null || echo "?")
CPU_ARCH=$(uname -m 2>/dev/null || echo "unknown")

# Total RAM in MB (compatible with older coreutils)
if command -v free &> /dev/null; then
    RAM_MB=$(free -m | awk '/^Mem:/{print $2}')
elif command -v awk &> /dev/null && [ -r /proc/meminfo ]; then
    RAM_MB=$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)
else
    RAM_MB=0
fi

RAM_GB=$(awk -v mb="$RAM_MB" 'BEGIN{printf "%.1f", mb/1024}')

echo ""
echo "╭─────────────────┬──────────────────────────────────────────╮"
printf "│ %-15s │ %-40s │\n" "Component" "Details"
echo "├─────────────────┼──────────────────────────────────────────┤"
printf "│ %-15s │ %-40s │\n" "CPU" "$CPU_MODEL"
printf "│ %-15s │ %-40s │\n" "Cores" "$CPU_CORES"
printf "│ %-15s │ %-40s │\n" "Architecture" "$CPU_ARCH"
printf "│ %-15s │ %-40s │\n" "RAM" "${RAM_GB} GB (${RAM_MB} MB)"
echo "╰─────────────────┴──────────────────────────────────────────╯"
echo ""

# ---------------------------------------------------------------
# Minimum requirements check
# ---------------------------------------------------------------
MIN_RAM_MB=7500   # ~7.5 GB, allow a little margin for "8 GB" systems

if [ "$CPU_ARCH" != "x86_64" ] && [ "$CPU_ARCH" != "amd64" ]; then
    echo "❌ Unsupported architecture: $CPU_ARCH"
    echo "   These SLMs require a 64-bit x86_64 CPU."
    exit 1
fi

if [ "$RAM_MB" -lt "$MIN_RAM_MB" ]; then
    echo "❌ Insufficient RAM: detected ${RAM_GB} GB (minimum required: 7.5 GB)."
    echo "   The smallest models in this list need ~0.7 GB just for weights,"
    echo "   plus the OS and context, so less than ~7.5 GB is not viable."
    echo "   Free up memory or use a machine with more RAM."
    exit 1
fi

echo "✅ Hardware meets the minimum requirements (x86_64 CPU, ≥ 7.5 GB RAM)."
echo ""

# ---------------------------------------------------------------
# Whitelist of SLMs for 8GB RAM / CPU-only, lightest first
# ---------------------------------------------------------------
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

echo ">>> Recommended SLMs for your hardware, lightest first:"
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
echo "   (On your i5 CPU with ${RAM_GB}GB RAM, expect roughly 3–8 tokens/s depending on model size)"
