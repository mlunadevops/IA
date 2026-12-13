#!/usr/bin/env bash
set -euo pipefail

echo ">>> Checking that Ollama is available..."
if ! command -v ollama &> /dev/null; then
    echo "❌ Ollama is not installed. Please run your Ollama install script first."
    exit 1
fi

if ! ollama list &> /dev/null; then
    echo "⚠️  Ollama CLI is installed, but the Ollama service is not responding."
    echo "   Start it first with: systemctl start ollama (or 'ollama serve')"
    exit 1
fi

# ---------------------------------------------------------------
# Detect hardware: CPU model, cores, architecture, AVX/AVX2 and RAM
# ---------------------------------------------------------------
echo ""
echo ">>> Detecting hardware..."

CPU_MODEL=$(awk -F': ' '/model name/{gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2; exit}' /proc/cpuinfo 2>/dev/null || echo "Unknown")
CPU_CORES=$(nproc 2>/dev/null || echo "?")
CPU_ARCH=$(uname -m 2>/dev/null || echo "unknown")

if grep -qw "avx2" /proc/cpuinfo 2>/dev/null; then
    CPU_SIMD="AVX2 (Fast)"
    AVX_LEVEL=2
elif grep -qw "avx" /proc/cpuinfo 2>/dev/null; then
    CPU_SIMD="AVX only (Legacy CPU - prefer ≤1.7B models)"
    AVX_LEVEL=1
else
    CPU_SIMD="No AVX (Very slow CPU inference)"
    AVX_LEVEL=0
fi

if command -v free &> /dev/null; then
    RAM_MB=$(free -m | awk '/^Mem:/{print $2}')
    AVAIL_RAM_MB=$(free -m | awk '/^Mem:/{print $7}')
elif [ -r /proc/meminfo ]; then
    RAM_MB=$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)
    AVAIL_RAM_MB=$(awk '/MemAvailable/{printf "%d", $2/1024}' /proc/meminfo)
else
    RAM_MB=0
    AVAIL_RAM_MB=0
fi

RAM_GB=$(awk -v mb="$RAM_MB" 'BEGIN{printf "%.1f", mb/1024}')
AVAIL_RAM_GB=$(awk -v mb="$AVAIL_RAM_MB" 'BEGIN{printf "%.1f", mb/1024}')

# Resolve Ollama models directory
if [ -n "${OLLAMA_MODELS:-}" ]; then
    OLLAMA_DIR="$OLLAMA_MODELS"
elif [ -d "/usr/share/ollama/.ollama/models" ]; then
    OLLAMA_DIR="/usr/share/ollama/.ollama/models"
elif [ -d "$HOME/.ollama/models" ]; then
    OLLAMA_DIR="$HOME/.ollama/models"
else
    OLLAMA_DIR="/"
fi

DISK_AVAIL_GB=$(df -BG "$OLLAMA_DIR" 2>/dev/null | awk 'NR==2{gsub("G",""); print $4}' || echo "0")

echo ""
echo "╭─────────────────┬────────────────────────────────────────────────────╮"
printf "│ %-15s │ %-50.50s │\n" "Component" "Details"
echo "├─────────────────┼────────────────────────────────────────────────────┤"
printf "│ %-15s │ %-50.50s │\n" "CPU" "$CPU_MODEL"
printf "│ %-15s │ %-50.50s │\n" "Cores / Arch" "${CPU_CORES} cores (${CPU_ARCH})"
printf "│ %-15s │ %-50.50s │\n" "Vector Instr." "$CPU_SIMD"
printf "│ %-15s │ %-50.50s │\n" "RAM (Total/Free)" "${RAM_GB} GB total / ${AVAIL_RAM_GB} GB available"
printf "│ %-15s │ %-50.50s │\n" "Free Disk" "${DISK_AVAIL_GB} GB (${OLLAMA_DIR})"
echo "╰─────────────────┴────────────────────────────────────────────────────╯"
echo ""

# ---------------------------------------------------------------
# Minimum requirements check
# ---------------------------------------------------------------
MIN_RAM_MB=2048

if [ "$CPU_ARCH" != "x86_64" ] && [ "$CPU_ARCH" != "amd64" ]; then
    echo "❌ Unsupported architecture: $CPU_ARCH"
    echo "   These SLMs require a 64-bit x86_64 CPU."
    exit 1
fi

if [ "$RAM_MB" -lt "$MIN_RAM_MB" ]; then
    echo "❌ Insufficient RAM: detected ${RAM_GB} GB (minimum recommended: 2.0 GB)."
    echo "   Allocate more RAM to this container/VM."
    exit 1
fi

echo "✅ Hardware meets minimum baseline (x86_64 CPU, ≥ 2.0 GB RAM)."

# ---------------------------------------------------------------
# Dynamic hardware tier & recommendation engine
# ---------------------------------------------------------------
if [ "$AVX_LEVEL" -eq 2 ] && [ "$AVAIL_RAM_MB" -ge 6500 ]; then
    HW_TIER="Tier A (AVX2 + ≥6.5GB Free RAM) — Ideal for 3B–4B models"
    RECOMMENDED_TAGS=("qwen3:4b" "gemma3:4b" "phi4-mini:3.8b")
elif [ "$AVX_LEVEL" -eq 2 ] && [ "$AVAIL_RAM_MB" -ge 3500 ]; then
    HW_TIER="Tier B (AVX2 + 3.5–6.5GB Free RAM) — Ideal for 1.5B–3B models"
    RECOMMENDED_TAGS=("qwen2.5-coder:1.5b" "qwen3:1.7b" "qwen2.5:3b")
elif [ "$AVX_LEVEL" -eq 1 ] && [ "$AVAIL_RAM_MB" -ge 3000 ]; then
    HW_TIER="Tier C (AVX only / Legacy CPU) — Best with 0.5B–1.7B models"
    RECOMMENDED_TAGS=("qwen2.5-coder:1.5b" "qwen3:1.7b" "llama3.2:1b")
else
    HW_TIER="Tier D (Low RAM or No AVX) — Stick to Nano models (≤0.6B)"
    RECOMMENDED_TAGS=("qwen2.5-coder:0.5b" "qwen3:0.6b" "gemma3:270m")
fi

echo "🎯 Hardware Profile: $HW_TIER"
echo "   Recommended tags for this machine: ${RECOMMENDED_TAGS[*]}"
echo ""

# ---------------------------------------------------------------
# Whitelist of SLMs for CPU-only / LXC environments, lightest first
# Format: "tag|Name|SizeGB|Description"
# ---------------------------------------------------------------
declare -A MODELS=(
    ["1"]="gemma3:270m|Google Gemma 3 270M|0.25|Nano model, ideal for fine-tuning & ultra-fast responses"
    ["2"]="smollm2:360m|HuggingFace SmolLM2 360M|0.26|Ultra-compact CPU model, great for simple CLI/tool tasks"
    ["3"]="qwen2.5-coder:0.5b|Qwen2.5 Coder 0.5B|0.40|Fastest code/CLI specialist, ideal for fine-tuning (Cisco/scripts)"
    ["4"]="qwen3:0.6b|Qwen3 0.6B|0.52|Next-gen nano model, supports tool calling & /no_think mode"
    ["5"]="llama3.2:1b|Meta Llama 3.2 1B|0.70|Ultra-light, fast response, solid general capability"
    ["6"]="qwen2.5-coder:1.5b|Qwen2.5 Coder 1.5B|1.00|Great balance of speed & CLI/JSON precision on light CPUs"
    ["7"]="qwen2.5:1.5b|Qwen2.5 1.5B|1.00|Lightweight general model, good multilingual support"
    ["8"]="gemma3:1b|Google Gemma 3 1B|1.00|Ultra-light, 128K context, multilingual"
    ["9"]="qwen3:1.7b|Qwen3 1.7B|1.40|Strong logic & instruction following, supports /no_think"
    ["10"]="smollm2:1.7b|HuggingFace SmolLM2 1.7B|1.80|Designed for edge CPU devices, native tool support"
    ["11"]="qwen2.5:3b|Qwen2.5 3B|2.00|Solid overall performance (slower on pre-AVX2 CPUs)"
    ["12"]="phi3:mini|Microsoft Phi-3 Mini|2.20|Relatively strong reasoning"
    ["13"]="gemma4:e2b|Google Gemma 4 E2B|2.50|Designed for edge devices, balanced"
    ["14"]="phi3.5:mini|Microsoft Phi-3.5 Mini|3.50|Outstanding reasoning and coding (heavy for old CPUs)"
    ["15"]="phi4-mini:3.8b|Microsoft Phi-4 Mini|3.50|Updated Phi mini version (requires ~8GB+ RAM)"
    ["16"]="llama3.2:3b|Meta Llama 3.2 3B|3.50|CPU classic, stable and reliable (heavy for old CPUs)"
    ["17"]="gemma3:4b|Google Gemma 3 4B|3.30|Strong multilingual & instruction following, great upgrade from 1B"
    ["18"]="qwen3:4b|Qwen3 4B|2.60|Fast 4B reasoning & CLI model, supports /no_think mode"
    ["19"]="gemma4:e4b|Google Gemma 4 E4B|4.80|Higher-capacity Gemma 4 edge model (fits in 10GB RAM)"
)

INSTALLED_MODELS=$(ollama list 2>/dev/null | awk 'NR>1 {print $1}' | sed 's/:latest$//' || true)

echo ">>> Available SLMs (sorted lightest to heaviest):"
echo ""
for key in $(printf '%s\n' "${!MODELS[@]}" | sort -n); do
    IFS='|' read -r tag name size_gb desc <<< "${MODELS[$key]}"
    norm_tag="${tag%:latest}"

    status=""
    if echo "$INSTALLED_MODELS" | grep -qx "$norm_tag"; then
        status=" ✅ [INSTALLED]"
    fi

    rec_badge=""
    for rtag in "${RECOMMENDED_TAGS[@]}"; do
        if [ "$tag" = "$rtag" ]; then
            rec_badge=" ⭐ [RECOMMENDED FOR YOUR HW]"
            break
        fi
    done

    printf "  [%2s] %s%s%s\n" "$key" "$name" "$rec_badge" "$status"
    echo "       Tag: $tag  |  Est. Size: ~${size_gb}GB  |  $desc"
    echo ""
done

echo "  [ 0] Exit"
echo ""

while true; do
    read -rp "Enter the number of the model to download (0 to exit): " choice
    choice=$(echo "$choice" | xargs)

    if [ "$choice" = "0" ] || [ -z "$choice" ]; then
        echo "Exiting."
        exit 0
    fi

    if [[ "$choice" =~ ^[0-9]+$ ]] && [ -n "${MODELS[$choice]:-}" ]; then
        break
    fi

    echo "❌ Invalid option: '$choice'. Please select a valid number from the list or 0 to exit."
done

IFS='|' read -r tag name size_gb _ <<< "${MODELS[$choice]}"
est_ram_mb=$(awk -v g="$size_gb" 'BEGIN{printf "%d", g * 1024 + 1024}')
min_disk_gb=$(awk -v g="$size_gb" 'BEGIN{printf "%d", g + 1}')

# Check disk space before pulling
if [[ "$DISK_AVAIL_GB" =~ ^[0-9]+$ ]] && [ "$DISK_AVAIL_GB" -lt "$min_disk_gb" ]; then
    echo ""
    echo "❌ Insufficient disk space in $OLLAMA_DIR: ${DISK_AVAIL_GB} GB available (need at least ~${min_disk_gb} GB)."
    exit 1
fi

# Warn if hardware is tight for selected model
if [ "$AVAIL_RAM_MB" -lt "$est_ram_mb" ] || { [ "$AVX_LEVEL" -lt 2 ] && awk -v g="$size_gb" 'BEGIN{exit !(g >= 2.5)}'; }; then
    echo ""
    echo "⚠️  Warning: $name (~${size_gb}GB) may use significant memory or run slowly on your current setup."
    echo "   Available RAM: ${AVAIL_RAM_GB} GB | Vector support: ${CPU_SIMD}"
    read -rp "   Do you still want to proceed? (y/N): " confirm
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        echo "Download cancelled."
        exit 0
    fi
fi

echo ""
echo ">>> Downloading $name ($tag)..."
ollama pull "$tag"

echo ""
echo "✅ Done! Run it with: ollama run $tag"
if [[ "$tag" == qwen3* ]]; then
    echo "💡 Tip: For instant responses without long thinking chains on Qwen3, start your prompt with /no_think"
fi

read -rp "Do you want to start an interactive session with $tag now? (y/N): " run_now
if [[ "$run_now" =~ ^[Yy]$ ]]; then
    exec ollama run "$tag"
fi
```[cite: 2]

### Cómo probarlo en tu `elite01`
```bash
chmod +x model_install.sh
./model_install.sh
