#!/usr/bin/env bash
set -euo pipefail

echo ">>> Checking that Ollama is available..."
if ! command -v ollama &> /dev/null; then
    echo "❌ Ollama is not installed. Please run your Ollama install script first."
    exit 1
fi

# Check if Ollama daemon is active and reachable
if ! ollama list &> /dev/null; then
    echo "⚠️  Ollama CLI is installed, but the Ollama service is not responding."
    echo "   Start it first with: systemctl start ollama (or 'ollama serve')"
    exit 1
fi

# ---------------------------------------------------------------
# Detect hardware: CPU model, cores, architecture, AVX2 and RAM
# ---------------------------------------------------------------
echo ""
echo ">>> Detecting hardware..."

CPU_MODEL=$(awk -F': ' '/model name/{print $2; exit}' /proc/cpuinfo 2>/dev/null || echo "Unknown")
CPU_CORES=$(nproc 2>/dev/null || echo "?")
CPU_ARCH=$(uname -m 2>/dev/null || echo "unknown")

# Detect AVX / AVX2 support (crucial for CPU inference speed)
if grep -qw "avx2" /proc/cpuinfo 2>/dev/null; then
    CPU_SIMD="AVX2 (Fast)"
elif grep -qw "avx" /proc/cpuinfo 2>/dev/null; then
    CPU_SIMD="AVX only (Legacy CPU - prefer ≤1.7B models)"
else
    CPU_SIMD="No AVX (Very slow CPU inference)"
fi

# Total and Available RAM in MB (compatible with LXC containers & older coreutils)
if command -v free &> /dev/null; then
    RAM_MB=$(free -m | awk '/^Mem:/{print $2}')
    AVAIL_RAM_MB=$(free -m | awk '/^Mem:/{print $7}')
elif command -v awk &> /dev/null && [ -r /proc/meminfo ]; then
    RAM_MB=$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)
    AVAIL_RAM_MB=$(awk '/MemAvailable/{printf "%d", $2/1024}' /proc/meminfo)
else
    RAM_MB=0
    AVAIL_RAM_MB=0
fi

RAM_GB=$(awk -v mb="$RAM_MB" 'BEGIN{printf "%.1f", mb/1024}')
AVAIL_RAM_GB=$(awk -v mb="$AVAIL_RAM_MB" 'BEGIN{printf "%.1f", mb/1024}')

# Available disk space in Ollama directory or root (in GB)
OLLAMA_DIR="${OLLAMA_MODELS:-/usr/share/ollama/.ollama/models}"
[ ! -d "$OLLAMA_DIR" ] && OLLAMA_DIR="/"
DISK_AVAIL_GB=$(df -BG "$OLLAMA_DIR" 2>/dev/null | awk 'NR==2{gsub("G",""); print $4}' || echo "?")

echo ""
echo "╭─────────────────┬────────────────────────────────────────────────────╮"
printf "│ %-15s │ %-50.50s │\n" "Component" "Details"
echo "├─────────────────┼────────────────────────────────────────────────────┤"
printf "│ %-15s │ %-50.50s │\n" "CPU" "$CPU_MODEL"
printf "│ %-15s │ %-50.50s │\n" "Cores / Arch" "${CPU_CORES} cores (${CPU_ARCH})"
printf "│ %-15s │ %-50.50s │\n" "Vector Instr." "$CPU_SIMD"
printf "│ %-15s │ %-50.50s │\n" "RAM (Total/Free)" "${RAM_GB} GB total / ${AVAIL_RAM_GB} GB available"
printf "│ %-15s │ %-50.50s │\n" "Free Disk" "${DISK_AVAIL_GB} GB"
echo "╰─────────────────┴────────────────────────────────────────────────────╯"
echo ""

# ---------------------------------------------------------------
# Minimum requirements check
# ---------------------------------------------------------------
MIN_RAM_MB=3800   # Lowered to ~3.8 GB since ultra-light models (<1GB) run fine on 4GB+ LXC/VMs

if [ "$CPU_ARCH" != "x86_64" ] && [ "$CPU_ARCH" != "amd64" ]; then
    echo "❌ Unsupported architecture: $CPU_ARCH"
    echo "   These SLMs require a 64-bit x86_64 CPU."
    exit 1
fi

if [ "$RAM_MB" -lt "$MIN_RAM_MB" ]; then
    echo "❌ Insufficient RAM: detected ${RAM_GB} GB (minimum required: 3.8 GB)."
    echo "   Free up memory or allocate more RAM to this container/VM."
    exit 1
fi

echo "✅ Hardware meets the requirements (x86_64 CPU, ≥ 3.8 GB RAM)."
if [[ "$CPU_SIMD" == *"AVX only"* ]]; then
    echo "💡 Tip: Your CPU supports AVX without AVX2 (e.g., 2nd/3rd Gen Intel Core)."
    echo "   Models between 0.5B and 1.7B (options [1] to [9]) will feel noticeably snappier."
fi
echo ""

# ---------------------------------------------------------------
# Whitelist of SLMs for CPU-only / LXC environments, lightest first
# Format: "tag|Name|Size|Description"
# ---------------------------------------------------------------
declare -A MODELS=(
    ["1"]="gemma3:270m|Google Gemma 3 270M|~0.25GB|Nano model, ideal for fine-tuning & ultra-fast responses"
    ["2"]="smollm2:360m|HuggingFace SmolLM2 360M|~0.26GB|Ultra-compact CPU model, great for simple CLI/tool tasks"
    ["3"]="qwen2.5-coder:0.5b|Qwen2.5 Coder 0.5B|~0.40GB|Fastest code/CLI specialist, ideal for fine-tuning (Cisco/scripts)"
    ["4"]="qwen3:0.6b|Qwen3 0.6B|~0.52GB|Next-gen nano model, supports tool calling & /no_think mode"
    ["5"]="llama3.2:1b|Meta Llama 3.2 1B|~0.70GB|Ultra-light, fast response, solid general capability"
    ["6"]="qwen2.5-coder:1.5b|Qwen2.5 Coder 1.5B|~1.00GB|[RECOMMENDED] Best balance of speed & CLI/JSON precision on CPU"
    ["7"]="qwen2.5:1.5b|Qwen2.5 1.5B|~1.00GB|Lightweight general model, good multilingual support"
    ["8"]="gemma3:1b|Google Gemma 3 1B|~1.00GB|Ultra-light, 128K context, multilingual"
    ["9"]="qwen3:1.7b|Qwen3 1.7B|~1.40GB|Strong logic & instruction following, supports /no_think"
    ["10"]="smollm2:1.7b|HuggingFace SmolLM2 1.7B|~1.80GB|Designed for edge CPU devices, native tool support"
    ["11"]="qwen2.5:3b|Qwen2.5 3B|~2.00GB|Solid overall performance (slower on pre-AVX2 CPUs)"
    ["12"]="phi3:mini|Microsoft Phi-3 Mini|~2.20GB|Relatively strong reasoning"
    ["13"]="gemma4:e2b|Google Gemma 4 E2B|~2.50GB|Designed for edge devices, balanced"
    ["14"]="phi3.5:mini|Microsoft Phi-3.5 Mini|~3.50GB|Outstanding reasoning and coding (heavy for old CPUs)"
    ["15"]="phi4-mini:3.8b|Microsoft Phi-4 Mini|~3.50GB|Updated Phi mini version (requires ~8GB+ RAM)"
    ["16"]="llama3.2:3b|Meta Llama 3.2 3B|~3.50GB|CPU classic, stable and reliable (heavy for old CPUs)"
    ["17"]="gemma3:4b|Google Gemma 3 4B|~3.30GB|Strong multilingual & instruction following, great upgrade from 1B"
    ["18"]="qwen3:4b|Qwen3 4B|~2.60GB|Fast 4B reasoning & CLI model, supports /no_think mode"
    ["19"]="gemma4:e4b|Google Gemma 4 E4B|~4.80GB|Higher-capacity Gemma 4 edge model (fits in 10GB RAM)"
)

# Get already installed models to mark them in the menu
INSTALLED_MODELS=$(ollama list 2>/dev/null | awk 'NR>1 {print $1}' || true)

echo ">>> Recommended SLMs for your hardware (sorted lightest to heaviest):"
echo ""
for key in $(echo "${!MODELS[@]}" | tr ' ' '\n' | sort -n); do
    IFS='|' read -r tag name size desc <<< "${MODELS[$key]}"
    
    status=""
    if echo "$INSTALLED_MODELS" | grep -qx "$tag"; then
        status=" ✅ [INSTALLED]"
    fi

    printf "  [%2s] %s%s\n" "$key" "$name" "$status"
    echo "       Tag: $tag  |  Memory: $size  |  $desc"
    echo ""
done

echo "  [ 0] Exit"
echo ""
read -rp "Enter the number of the model to download (0 to exit): " choice

# Trim whitespace
choice=$(echo "$choice" | xargs)

if [ "$choice" = "0" ] || [ -z "$choice" ]; then
    echo "Exiting."
    exit 0
fi

if [ -z "${MODELS[$choice]:-}" ]; then
    echo "❌ Invalid option: '$choice'. Please enter a number between 0 and ${#MODELS[@]}."
    exit 1
fi

IFS='|' read -r tag name size _ <<< "${MODELS[$choice]}"

# Warn if user selects a heavy model (>2.5GB) on a system with limited free RAM or no AVX2
size_num=$(echo "$size" | tr -dc '0-9.')
if awk -v s="$size_num" 'BEGIN{exit !(s >= 3.0)}'; then
    if [[ "$CPU_SIMD" == *"AVX only"* ]] || [ "$AVAIL_RAM_MB" -lt 5500 ]; then
        echo ""
        echo "⚠️  Warning: $name ($size) may run slowly on your current CPU/available RAM."
        read -rp "   Do you still want to proceed? (y/N): " confirm
        if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
            echo "Download cancelled."
            exit 0
        fi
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
