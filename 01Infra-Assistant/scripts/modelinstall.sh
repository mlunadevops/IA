#!/usr/bin/env bash
# =============================================================================
#  modellinstall7.sh  —  Ollama Model Installer & Optimizer
#  Supports 3B–14B models, hardware-aware recommendations, Modelfile tuning
#  v2.0 — Bugs fixed, robustness improved
# =============================================================================
set -euo pipefail

# -----------------------------------------------------------------------------
# FIX #1: TMP_MODELFILE/cleanup eran un no-op (variable nunca asignada).
# Ahora usamos un array de archivos temporales y los limpiamos de verdad.
# -----------------------------------------------------------------------------
declare -a TMP_FILES=()
cleanup() {
    local f
    for f in "${TMP_FILES[@]:-}"; do
        [[ -n "$f" && -f "$f" ]] && rm -f "$f" || true
    done
}
trap cleanup EXIT INT TERM

# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------
trim() {
    # FIX #5: reemplaza `echo "$x" | xargs` (frágil con comillas/backslashes)
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

require_ollama() {
    if ! command -v ollama &>/dev/null; then
        echo "❌ Ollama is not installed. Please run your Ollama install script first." >&2
        exit 1
    fi
    if ! ollama list &>/dev/null; then
        echo "⚠️  Ollama CLI is installed, but the Ollama service is not responding." >&2
        echo "   Start it first with: systemctl start ollama (or 'ollama serve')" >&2
        exit 1
    fi
}

# -----------------------------------------------------------------------------
# Hardware detection
# -----------------------------------------------------------------------------
detect_hardware() {
    CPU_MODEL=$(awk -F': ' '/model name/{gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2; exit}' /proc/cpuinfo 2>/dev/null || echo "Unknown")
    CPU_CORES=$(nproc 2>/dev/null || echo "?")
    CPU_ARCH=$(uname -m 2>/dev/null || echo "unknown")

    if grep -qw "avx2" /proc/cpuinfo 2>/dev/null; then
        CPU_SIMD="AVX2 (Fast)"; AVX_LEVEL=2
    elif grep -qw "avx" /proc/cpuinfo 2>/dev/null; then
        CPU_SIMD="AVX only (Legacy CPU - 3B-4B models will be slower)"; AVX_LEVEL=1
    else
        CPU_SIMD="No AVX (Very slow CPU inference)"; AVX_LEVEL=0
    fi

    if command -v free &>/dev/null; then
        RAM_MB=$(free -m | awk '/^Mem:/{print $2}')
        AVAIL_RAM_MB=$(free -m | awk '/^Mem:/{print $7}')
    elif [[ -r /proc/meminfo ]]; then
        RAM_MB=$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)
        AVAIL_RAM_MB=$(awk '/MemAvailable/{printf "%d", $2/1024}' /proc/meminfo)
    else
        RAM_MB=0; AVAIL_RAM_MB=0
    fi
    RAM_MB=${RAM_MB:-0}; AVAIL_RAM_MB=${AVAIL_RAM_MB:-0}
    RAM_GB=$(awk -v mb="$RAM_MB" 'BEGIN{printf "%.1f", mb/1024}')
    AVAIL_RAM_GB=$(awk -v mb="$AVAIL_RAM_MB" 'BEGIN{printf "%.1f", mb/1024}')

    # Resolve Ollama models directory
    if [[ -n "${OLLAMA_MODELS:-}" ]]; then
        OLLAMA_DIR="$OLLAMA_MODELS"
    elif [[ -d "/usr/share/ollama/.ollama/models" ]]; then
        OLLAMA_DIR="/usr/share/ollama/.ollama/models"
    elif [[ -d "$HOME/.ollama/models" ]]; then
        OLLAMA_DIR="$HOME/.ollama/models"
    else
        OLLAMA_DIR="/"
    fi

    # FIX #2: fallback "0" bloqueaba la descarga si df fallaba.
    # Usamos "999" (desconocido => no bloquear) y validamos antes.
    DISK_AVAIL_GB=$(df -BG "$OLLAMA_DIR" 2>/dev/null | awk 'NR==2{gsub(/[^0-9]/,"",$4); print $4}' || echo "999")
    DISK_AVAIL_GB=${DISK_AVAIL_GB:-999}
}

print_hardware() {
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
}

# -----------------------------------------------------------------------------
# Baseline checks
# -----------------------------------------------------------------------------
# FIX #10: MIN_RAM_MB alineado con el mensaje (6.0 GB = 6144 MB)
check_baseline() {
    MIN_RAM_MB=6144

    if [[ "$CPU_ARCH" != "x86_64" && "$CPU_ARCH" != "amd64" ]]; then
        echo "❌ Unsupported architecture: $CPU_ARCH" >&2
        echo "   These SLMs require a 64-bit x86_64 CPU." >&2
        exit 1
    fi

    if [[ "$RAM_MB" -lt "$MIN_RAM_MB" ]]; then
        echo "❌ Insufficient RAM: detected ${RAM_GB} GB (minimum recommended for 3B–4B models: 6.0 GB)." >&2
        echo "   Allocate more RAM to this container/VM." >&2
        exit 1
    fi

    echo "✅ Hardware meets baseline for 3B–4B SLMs (x86_64 CPU, ≥ 6.0 GB RAM)."
}

# -----------------------------------------------------------------------------
# Hardware tier & recommendation engine
# -----------------------------------------------------------------------------
compute_tier() {
    if [[ "$AVX_LEVEL" -eq 2 && "$AVAIL_RAM_MB" -ge 14000 ]]; then
        HW_TIER="Tier A+ (AVX2 + ≥14GB Free RAM) — Ready for 14B tool-calling models (plus 3B–8B)"
        RECOMMENDED_TAGS=("qwen2.5-coder:14b" "qwen3:14b" "qwen3:4b")
        DEFAULT_CTX=8192
    elif [[ "$AVX_LEVEL" -eq 2 && "$AVAIL_RAM_MB" -ge 6500 ]]; then
        HW_TIER="Tier A (AVX2 + ≥6.5GB Free RAM) — Optimal for 3.8B–4B Unsloth models (and 7B–8B fits tightly)"
        RECOMMENDED_TAGS=("qwen3:4b" "gemma3:4b" "phi4-mini:3.8b")
        DEFAULT_CTX=4096
    elif [[ "$AVX_LEVEL" -eq 2 && "$AVAIL_RAM_MB" -ge 4500 ]]; then
        HW_TIER="Tier B (AVX2 + 4.5–6.5GB Free RAM) — Optimal for lightweight 3B models"
        RECOMMENDED_TAGS=("qwen2.5-coder:3b" "qwen2.5:3b" "qwen3:4b")
        DEFAULT_CTX=2048
    else
        HW_TIER="Tier C (Tight Free RAM or Legacy SIMD) — Use lightest 3B option & limit context"
        RECOMMENDED_TAGS=("qwen2.5-coder:3b" "qwen2.5:3b")
        DEFAULT_CTX=2048
    fi

    echo "🎯 Hardware Profile: $HW_TIER"
    echo "   Best fit for this machine: ${RECOMMENDED_TAGS[*]}"
    echo ""
}

# -----------------------------------------------------------------------------
# Model catalog (3B–14B)
# FIX #8: Gemma 4 repo corregido a `-unsloth-bnb-4bit` (convención Unsloth)
# FIX #9: Repos de 14B documentados explícitamente; los que no tienen repo
#         oficial Unsloth se marcan como "Ollama library only" (no inventado).
# -----------------------------------------------------------------------------
declare -A MODELS=(
    ["1"]="qwen2.5:3b|Qwen 2.5 3B|2.00|unsloth/Qwen2.5-3B-Instruct-bnb-4bit|Fast general & multilingual 3B model, easy to fine-tune"
    ["2"]="qwen2.5-coder:3b|Qwen 2.5 Coder 3B|2.00|unsloth/Qwen2.5-Coder-3B-Instruct-bnb-4bit|Code & CLI specialist (ideal for Cisco IOS/XE & scripts)"
    ["3"]="llama3.2:3b|Meta Llama 3.2 3B|2.00|unsloth/Llama-3.2-3B-Instruct-bnb-4bit|Stable classic 3B model with wide Unsloth notebook support"
    ["4"]="phi3.5|Microsoft Phi-3.5 Mini (3.8B)|2.20|unsloth/Phi-3.5-mini-instruct-bnb-4bit|Strong logic, technical reasoning & structured output"
    ["5"]="phi4-mini:3.8b|Microsoft Phi-4 Mini (3.8B)|2.50|unsloth/Phi-4-mini-instruct-bnb-4bit|Updated Phi mini architecture, high CLI & reasoning accuracy"
    ["6"]="qwen3:4b|Qwen 3 4B|2.60|unsloth/Qwen3-4B-unsloth-bnb-4bit|Fast 4B reasoning & instruction model, supports /no_think"
    ["7"]="gemma3:4b|Google Gemma 3 4B|3.30|unsloth/gemma-3-4b-it-bnb-4bit|Strong multilingual & instruction following, great upgrade from 1B"
    ["8"]="gemma4:e4b|Google Gemma 4 E4B|4.80|unsloth/gemma-4-E4B-it-unsloth-bnb-4bit|Higher-capacity Gemma 4 multimodal/edge model (fits in 10GB RAM)"
    ["9"]="qwen2.5:7b|Qwen 2.5 7B Instruct|4.70|unsloth/Qwen2.5-7B-Instruct-bnb-4bit|Stronger reasoning & CLI accuracy (heavier on CPU/10GB RAM)"
    ["10"]="qwen2.5-coder:7b|Qwen 2.5 Coder 7B|4.70|unsloth/Qwen2.5-Coder-7B-Instruct-bnb-4bit|Code, CLI, YAML/JSON & scripts specialist (FortiOS/Cisco IOS)"
    ["11"]="llama3.1:8b|Meta Llama 3.1 8B|4.90|unsloth/Meta-Llama-3.1-8B-Instruct-bnb-4bit|Strong instruction following & tool/function calling (JSON)"
    ["12"]="deepseek-r1:7b|DeepSeek R1 7B|4.70|unsloth/DeepSeek-R1-Distill-Qwen-7B-bnb-4bit|Step-by-step reasoning (BGP, IPsec VPN, complex troubleshooting)"
    ["13"]="qwen3:8b|Qwen 3 8B|5.20|unsloth/Qwen3-8B-unsloth-bnb-4bit|Newer hybrid Qwen reasoning/instruct model (supports /no_think)"
    ["14"]="mistral:7b|Mistral 7B|4.10|unsloth/mistral-7b-instruct-v0.3-bnb-4bit|Lighter 7B (~600MB less RAM), fast CPU inference & log summaries"
    ["15"]="qwen2.5-coder:14b|Qwen 2.5 Coder 14B|9.00|Ollama library only (no official Unsloth bnb-4bit)|Top 14B for real device tool calling, CLI, Netmiko/Ansible & JSON schemas"
    ["16"]="qwen3:14b|Qwen 3 14B|9.30|Ollama library only (no official Unsloth bnb-4bit)|Strong multi-step troubleshooting (OSPF/BGP/VRF) with tool support"
    ["17"]="cogito:14b|Cogito 14B|9.00|Ollama library only (no official Unsloth bnb-4bit)|Alternative 14B with tool support & instruction adherence for diagnostics"
)

# FIX #4: normalización correcta de tags instalados (incluye :latest)
get_installed_norm() {
    ollama list 2>/dev/null | awk 'NR>1 {print $1}' | while IFS= read -r t; do
        printf '%s\n' "${t%:latest}"
    done | sort -u
}

list_models() {
    local installed_norm
    installed_norm=$(get_installed_norm || true)

    echo ">>> Available Models (3B–8B Unsloth-ready + 14B Network Agents):"
    echo ""
    for key in $(printf '%s\n' "${!MODELS[@]}" | sort -n); do
        IFS='|' read -r tag name size_gb unsloth_repo desc <<< "${MODELS[$key]}"
        local norm_tag="${tag%:latest}"

        local status=""
        if printf '%s\n' "$installed_norm" | grep -qx "$norm_tag"; then
            status=" ✅ [INSTALLED]"
        fi

        local rec_badge=""
        for rtag in "${RECOMMENDED_TAGS[@]}"; do
            if [[ "$tag" == "$rtag" ]]; then
                rec_badge=" ⭐ [RECOMMENDED FOR YOUR HW]"
                break
            fi
        done

        printf "  [%2s] %s%s%s\n" "$key" "$name" "$rec_badge" "$status"
        echo "       Ollama Tag   : $tag  |  Est. Size: ~${size_gb}GB"
        echo "       Unsloth Repo : $unsloth_repo"
        echo "       Notes        : $desc"
        echo ""
    done

    echo "  [ 0] Exit"
    echo ""
}

prompt_model_choice() {
    while true; do
        read -rp "Enter the number of the model to download (0 to exit): " choice
        choice=$(trim "$choice")

        if [[ "$choice" == "0" || -z "$choice" ]]; then
            echo "Exiting."
            exit 0
        fi

        if [[ "$choice" =~ ^[0-9]+$ && -n "${MODELS[$choice]:-}" ]]; then
            break
        fi
        echo "❌ Invalid option: '$choice'. Please select a valid number from the list or 0 to exit."
    done
}

# -----------------------------------------------------------------------------
# Download with safeguards
# -----------------------------------------------------------------------------
download_model() {
    local tag="$1" name="$2" size_gb="$3"

    # FIX #3: estimación de RAM más realista para modelos ≥7B
    # Base: pesos (size_gb) + KV cache + overhead. Para 14B añadimos 2.5GB extra.
    local est_ram_mb
    if awk -v g="$size_gb" 'BEGIN{exit !(g >= 7)}'; then
        est_ram_mb=$(awk -v g="$size_gb" 'BEGIN{printf "%d", g*1024 + 2560}')
    else
        est_ram_mb=$(awk -v g="$size_gb" 'BEGIN{printf "%d", g*1024 + 1200}')
    fi

    local min_disk_gb
    min_disk_gb=$(awk -v g="$size_gb" 'BEGIN{printf "%d", g + 2}')

    if [[ "$DISK_AVAIL_GB" =~ ^[0-9]+$ && "$DISK_AVAIL_GB" -lt "$min_disk_gb" ]]; then
        echo "" >&2
        echo "❌ Insufficient disk space in $OLLAMA_DIR: ${DISK_AVAIL_GB} GB available (need at least ~${min_disk_gb} GB)." >&2
        exit 1
    fi

    if [[ "$AVAIL_RAM_MB" -lt "$est_ram_mb" || "$AVX_LEVEL" -lt 2 ]]; then
        echo "" >&2
        echo "⚠️  Warning: $name (~${size_gb}GB) may run slowly or leave tight RAM headroom on your current setup." >&2
        echo "   Estimated runtime RAM: ~$((est_ram_mb/1024)) GB | Available: ${AVAIL_RAM_GB} GB | Vector: ${CPU_SIMD}" >&2
        read -rp "   Do you still want to proceed? (y/N): " confirm
        if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
            echo "Download cancelled."
            exit 0
        fi
    fi

    echo ""
    echo ">>> Downloading $name ($tag)..."
    if ! ollama pull "$tag"; then
        echo "❌ Failed to pull model '$tag'. Verify network access or tag availability in Ollama." >&2
        exit 1
    fi
}

# -----------------------------------------------------------------------------
# Modelfile helpers
# -----------------------------------------------------------------------------
# FIX #7: escape robusto para SYSTEM (", \, $, `)
escape_for_modelfile() {
    local s="$1"
    s="${s//\\/\\\\}"   # backslash first
    s="${s//\"/\\\"}"   # double quote
    s="${s//\$/\\\$}"   # dollar
    s="${s//\`/\\\`}"   # backtick
    printf '%s' "$s"
}

write_modelfile() {
    local outfile="$1" base_tag="$2" ctx="$3" temp="$4" threads="$5" sys_prompt="$6"
    {
        echo "FROM $base_tag"
        echo "PARAMETER num_ctx $ctx"
        echo "PARAMETER num_thread $threads"
        echo "PARAMETER temperature $temp"
        if [[ -n "$sys_prompt" ]]; then
            echo "SYSTEM \"$(escape_for_modelfile "$sys_prompt")\""
        fi
    } > "$outfile"
    # FIX #1: registrar el archivo temporal para limpieza real
    TMP_FILES+=("$outfile")
}

# FIX #6: nombre por defecto coherente: "qwen2.5:3b" -> "qwen2.5-3b-net"
default_net_name() {
    local t="${1//:/-}"
    printf '%s-net' "$t"
}

# -----------------------------------------------------------------------------
# Interactive optimization flow
# -----------------------------------------------------------------------------
DEFAULT_SYS_PROMPT="You are a senior network engineer specializing in troubleshooting (Cisco IOS XE, OSPF, BGP, VLANs, MTU). Respond directly, in a structured way, and with exact CLI commands."

create_optimized_variant() {
    local base_tag="$1"

    echo ""
    echo "---------------------------------------------------------------"
    echo "⚙️  OPTIONAL: CREATE A CUSTOM OPTIMIZED MODEL VARIANT"
    echo "---------------------------------------------------------------"
    echo "This creates a lightweight derivative profile on top of '$base_tag' without"
    echo "duplicating model weights on disk. You can tune:"
    echo "  • Model Name   : Custom Ollama tag for your tuned profile."
    echo "  • Temperature  : Controls creativity vs. precision (0.1 = strict/CLI, 0.7 = creative)."
    echo "  • Context Size : Max memory window in tokens (lower = faster & uses less RAM)."
    echo "  • CPU Threads  : Automatically tuned to your ${CPU_CORES}-core processor."
    echo "  • System Prompt: Optional default prompt saved into a Modelfile."
    echo ""

    read -rp "Do you want to create an optimized variant now? (y/N): " opt_choice
    opt_choice=$(trim "$opt_choice")

    if [[ ! "$opt_choice" =~ ^[Yy]$ ]]; then
        # Offer pure-SYSTEM Modelfile instead
        echo ""
        read -rp "Do you want to create a default system prompt (SYSTEM) in a Modelfile for '$base_tag'? (y/N): " sys_only
        sys_only=$(trim "$sys_only")
        if [[ ! "$sys_only" =~ ^[Yy]$ ]]; then
            ACTIVE_TAG="$base_tag"
            return 0
        fi

        local def_name
        def_name=$(default_net_name "$base_tag")
        read -rp "   New model name [default: $def_name]: " input_name
        input_name=$(trim "$input_name")
        OPT_NAME="${input_name:-$def_name}"

        echo "   Enter your default system prompt (leave empty and press Enter to use the networking example):"
        echo "   [Example: $DEFAULT_SYS_PROMPT]"
        read -rp "   > " input_sys
        OPT_SYS_PROMPT="${input_sys:-$DEFAULT_SYS_PROMPT}"

        local mf="Modelfile-${OPT_NAME//:/-}"
        write_modelfile "$mf" "$base_tag" 8192 0.2 "${CPU_CORES:-2}" "$OPT_SYS_PROMPT"

        echo ""
        echo ">>> Saved Modelfile to: ./$mf"
        echo ">>> Creating model '$OPT_NAME' with ollama create..."
        if ollama create "$OPT_NAME" -f "$mf"; then
            echo ""
            echo "✅ Model '$OPT_NAME' created successfully!"
            ACTIVE_TAG="$OPT_NAME"
        else
            echo ""
            echo "❌ Failed to create model '$OPT_NAME'. Falling back to base model '$base_tag'." >&2
            ACTIVE_TAG="$base_tag"
        fi
        return 0
    fi

    # Full optimization flow
    local opt_threads
    if [[ "$CPU_CORES" =~ ^[0-9]+$ && "$CPU_CORES" -ge 4 ]]; then
        opt_threads=$((CPU_CORES - 1))
    else
        opt_threads="${CPU_CORES:-2}"
    fi

    local def_opt_name="${base_tag//:/-}-opt"

    # 1) Name
    while true; do
        read -rp "1) Custom model name [default: $def_opt_name]: " input_name
        input_name=$(trim "$input_name")
        OPT_NAME="${input_name:-$def_opt_name}"
        [[ "$OPT_NAME" =~ ^[a-zA-Z0-9._:-]+$ ]] && break
        echo "❌ Invalid name. Use only letters, numbers, dots, dashes, underscores, or colons."
    done

    # 2) Temperature
    echo ""
    echo "   Temperature guide: [0.1] Strict/Deterministic (CLI, Cisco, code) | [0.5] Balanced | [0.8] Creative"
    while true; do
        read -rp "2) Temperature (0.0 to 1.0) [default: 0.1]: " input_temp
        input_temp=$(trim "$input_temp")
        OPT_TEMP="${input_temp:-0.1}"
        if awk -v t="$OPT_TEMP" 'BEGIN{exit !(t ~ /^[0-9]+(\.[0-9]+)?$/ && t >= 0.0 && t <= 1.0)}'; then
            break
        fi
        echo "❌ Invalid value. Enter a number between 0.0 and 1.0 (e.g., 0.1)."
    done

    # 3) Context window
    echo ""
    echo "   Context guide: [2048] Fast & low RAM | [4096] Balanced | [8192] Long docs/RAG (uses more RAM)"
    while true; do
        read -rp "3) Context window size (num_ctx) [default: $DEFAULT_CTX]: " input_ctx
        input_ctx=$(trim "$input_ctx")
        OPT_CTX="${input_ctx:-$DEFAULT_CTX}"
        if [[ "$OPT_CTX" =~ ^[0-9]+$ && "$OPT_CTX" -ge 512 && "$OPT_CTX" -le 32768 ]]; then
            break
        fi
        echo "❌ Invalid value. Enter an integer between 512 and 32768 (e.g., 2048)."
    done

    # 4) System prompt
    echo ""
    read -rp "4) Do you want to create a default system prompt (SYSTEM) for this model? (y/N): " sys_choice
    sys_choice=$(trim "$sys_choice")
    OPT_SYS_PROMPT=""
    if [[ "$sys_choice" =~ ^[Yy]$ ]]; then
        echo "   Enter your default system prompt (leave empty and press Enter to use the networking example):"
        echo "   [Example: $DEFAULT_SYS_PROMPT]"
        read -rp "   > " input_sys
        OPT_SYS_PROMPT="${input_sys:-$DEFAULT_SYS_PROMPT}"
    fi

    local mf="Modelfile-${OPT_NAME//:/-}"
    write_modelfile "$mf" "$base_tag" "$OPT_CTX" "$OPT_TEMP" "$opt_threads" "$OPT_SYS_PROMPT"

    echo ""
    echo ">>> Saved Modelfile to: ./$mf"
    echo ">>> Creating optimized model '$OPT_NAME'..."
    echo "    Base Model  : $base_tag"
    echo "    Context     : $OPT_CTX tokens"
    echo "    Temperature : $OPT_TEMP"
    echo "    CPU Threads : $opt_threads"
    [[ -n "$OPT_SYS_PROMPT" ]] && echo "    System      : $OPT_SYS_PROMPT"

    if ollama create "$OPT_NAME" -f "$mf"; then
        echo ""
        echo "✅ Optimized model '$OPT_NAME' created successfully!"
        ACTIVE_TAG="$OPT_NAME"
    else
        echo ""
        echo "❌ Failed to create optimized model '$OPT_NAME'. Falling back to base model '$base_tag'." >&2
        ACTIVE_TAG="$base_tag"
    fi
}

# -----------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------
main() {
    echo ">>> Checking that Ollama is available..."
    require_ollama

    echo ""
    echo ">>> Detecting hardware..."
    detect_hardware
    print_hardware
    check_baseline
    compute_tier

    list_models
    prompt_model_choice

    IFS='|' read -r tag name size_gb unsloth_repo _ <<< "${MODELS[$choice]}"
    download_model "$tag" "$name" "$size_gb"

    ACTIVE_TAG="$tag"
    create_optimized_variant "$tag"

    echo ""
    echo "==============================================================="
    echo "✅ Setup Complete!"
    echo "   Base Model   : $tag"
    if [[ "$ACTIVE_TAG" != "$tag" ]]; then
        echo "   Tuned Model  : $ACTIVE_TAG"
    fi
    echo "   Run locally  : ollama run $ACTIVE_TAG"
    echo "   Unsloth Repo : $unsloth_repo"
    if [[ "$tag" == qwen3* ]]; then
        echo "   💡 Qwen3 Tip : Start prompts with /no_think for instant responses without long reasoning."
    fi
    echo "==============================================================="

    read -rp "Do you want to start an interactive session with $ACTIVE_TAG now? (y/N): " run_now
    if [[ "$run_now" =~ ^[Yy]$ ]]; then
        exec ollama run "$ACTIVE_TAG"
    fi
}

main "$@"
