#!/usr/bin/env bash
# create-sentinel-nx.sh
# Creates a Sentinel-NX derived model from a base GGUF with an optimized Modelfile.
# Independent of any MCP or LLM client: it only talks to Ollama.
set -euo pipefail

# ---------- Configurable parameters ----------
BASE_MODEL="${BASE_MODEL:-hf.co/tnadmin/Sentinel-NX:Q8_0}"
OUT_MODEL="${OUT_MODEL:-sentinel-nx-cfg}"
NUM_CTX="${NUM_CTX:-8192}"
TEMP="${TEMP:-0}"
REPEAT_PENALTY="${REPEAT_PENALTY:-1.1}"
MAX_THREAD="${MAX_THREAD:-8}"

# NUM_THREAD is intentionally NOT defaulted here; see step 3.
# SYSTEM_PROMPT is parameterizable. Default = Cisco IOS-XE (Sentinel-NX domain).
SYSTEM_PROMPT="${SYSTEM_PROMPT:-You are a Cisco IOS-XE configuration assistant (not IOS-XR, not NX-OS, not JunOS).
Output ONLY the raw configuration lines. No markdown fences, no explanations, no comments.
Do not include 'configure terminal' or 'end'; output only the commands inside configuration mode.
Use exactly one leading space for sub-commands under 'interface' and other blocks.
Separate independent configuration blocks with a single '!' line.
Do not invent values. Do not add commands that were not explicitly requested
(no 'no shutdown', no 'spanning-tree', no descriptions unless asked).
Use only valid Cisco IOS-XE commands. If unsure about a command syntax, output: UNSUPPORTED_COMMAND: <command>
If a required value is missing, output exactly: MISSING_VALUE: <what is missing>
If multiple values are missing, output one MISSING_VALUE line per missing value.
If no configuration change is needed, output exactly: NO_CHANGE}"

# ---------- 0. Help ----------
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'EOF'
Usage: modelfile.sh

Creates a derived Ollama model from a base GGUF with a tuned Modelfile.

Environment variables:
  BASE_MODEL        Base GGUF model (default: hf.co/tnadmin/Sentinel-NX:Q8_0)
  OUT_MODEL         Derived model name (default: sentinel-nx-cfg)
  NUM_CTX           Context size (default: 8192)
  NUM_THREAD        Threads (default: nproc-1, capped at MAX_THREAD)
  MAX_THREAD        Max threads when auto-computing (default: 8)
  TEMP              Temperature (default: 0)
  REPEAT_PENALTY    Repeat penalty (default: 1.1)
  SYSTEM_PROMPT     System prompt (default: Cisco IOS-XE assistant)

Examples:
  ./modelfile.sh
  OUT_MODEL=sentinel-strict NUM_CTX=4096 ./modelfile.sh
  BASE_MODEL=llama3.1:8b OUT_MODEL=my-assistant ./modelfile.sh
EOF
    exit 0
fi

# ---------- 1. Verify Ollama is available and running ----------
if ! command -v ollama &>/dev/null; then
    echo "❌ Ollama is not installed. Run ollama.sh first." >&2
    exit 1
fi
if ! timeout 5 ollama list &>/dev/null; then
    echo "⚠️  Ollama service is not responding (timeout 5s). Start it: sudo systemctl start ollama" >&2
    exit 1
fi

# ---------- 2. Verify the base model exists locally (offer to pull) ----------
# Use exact match on the NAME column to avoid prefix/regex false positives.
if ! ollama list | awk 'NR>1 {print $1}' | grep -Fxq "$BASE_MODEL"; then
    echo "⚠️  Base model '${BASE_MODEL}' not found locally."
    if [ ! -t 0 ]; then
        echo "❌ stdin is not a TTY; cannot prompt. Run: ollama pull ${BASE_MODEL}" >&2
        exit 1
    fi
    read -rp "   Pull it now? [y/N]: " pull_now
    if [[ "$pull_now" =~ ^[Yy]$ ]]; then
        ollama pull "$BASE_MODEL"
    else
        echo "Aborted." >&2
        exit 1
    fi
fi

# ---------- 3. NUM_THREAD: dynamic default, explicit override ----------
# Respect cgroups v2 CPU quota when present (containers, systemd slices).
CORES=$(nproc 2>/dev/null || echo 2)
if [ -r /sys/fs/cgroup/cpu.max ]; then
    read -r quota period < /sys/fs/cgroup/cpu.max || true
    if [ "${quota:-max}" != "max" ] && [ "${period:-0}" -gt 0 ] 2>/dev/null; then
        cg_cores=$(( (quota + period - 1) / period ))
        if [ "$cg_cores" -lt "$CORES" ] && [ "$cg_cores" -gt 0 ]; then
            CORES="$cg_cores"
        fi
    fi
fi

if [ -z "${NUM_THREAD:-}" ]; then
    # Default: cores - 1 (leave 1 core for the OS/Ollama/network), min 1, max MAX_THREAD
    if [ "$CORES" -gt 1 ]; then
        NUM_THREAD=$(( CORES - 1 ))
    else
        NUM_THREAD=1
    fi
    if [ "$NUM_THREAD" -gt "$MAX_THREAD" ]; then
        NUM_THREAD="$MAX_THREAD"
    fi
    echo ">>> NUM_THREAD not set; using dynamic default: ${NUM_THREAD} (detected cores: ${CORES}, max: ${MAX_THREAD})"
else
    # Explicit override: cap to available cores
    if [ "$NUM_THREAD" -gt "$CORES" ]; then
        echo "⚠️  NUM_THREAD=${NUM_THREAD} exceeds available cores (${CORES}). Capping to ${CORES}." >&2
        NUM_THREAD="$CORES"
    fi
    echo ">>> NUM_THREAD override: ${NUM_THREAD} (detected cores: ${CORES})"
fi

# ---------- 3b. Sanity checks ----------
if ! [[ "$NUM_CTX" =~ ^[0-9]+$ ]] || [ "$NUM_CTX" -lt 512 ]; then
    echo "❌ NUM_CTX must be an integer >= 512 (got: ${NUM_CTX})." >&2
    exit 1
fi
if [ "$NUM_CTX" -gt 32768 ]; then
    echo "⚠️  NUM_CTX=${NUM_CTX} is large; ensure you have enough RAM/VRAM." >&2
fi
if [[ "$SYSTEM_PROMPT" == *'"""'* ]]; then
    echo "❌ SYSTEM_PROMPT cannot contain triple quotes (\"\"\")." >&2
    exit 1
fi

# ---------- 4. Build the Modelfile ----------
MODELFILE="$(mktemp /tmp/Modelfile.XXXXXX)"
trap 'rm -f "$MODELFILE"' EXIT

# Use a quoted heredoc so the shell does NOT expand $, backticks or backslashes
# inside the template. Placeholders are substituted explicitly afterwards.
cat > "$MODELFILE" <<'EOF'
FROM __BASE_MODEL__

SYSTEM """
__SYSTEM_PROMPT__
"""

PARAMETER temperature __TEMP__
PARAMETER num_ctx __NUM_CTX__
PARAMETER num_thread __NUM_THREAD__
PARAMETER repeat_penalty __REPEAT_PENALTY__
PARAMETER stop "```"
PARAMETER stop "Explanation:"
EOF

# Substitute single-line placeholders with sed (safe: no regex metachars in values).
sed -i \
    -e "s|__BASE_MODEL__|${BASE_MODEL}|g" \
    -e "s|__TEMP__|${TEMP}|g" \
    -e "s|__NUM_CTX__|${NUM_CTX}|g" \
    -e "s|__NUM_THREAD__|${NUM_THREAD}|g" \
    -e "s|__REPEAT_PENALTY__|${REPEAT_PENALTY}|g" \
    "$MODELFILE"

# Substitute the multi-line SYSTEM_PROMPT with awk (sed cannot handle newlines in RHS).
awk -v prompt="$SYSTEM_PROMPT" '
    /__SYSTEM_PROMPT__/ { print prompt; next }
    { print }
' "$MODELFILE" > "${MODELFILE}.tmp" && mv "${MODELFILE}.tmp" "$MODELFILE"

echo ">>> Creating model '${OUT_MODEL}' from '${BASE_MODEL}'..."
ollama create "$OUT_MODEL" -f "$MODELFILE"

# ---------- 5. Verify the model was created and inspectable ----------
# `ollama show` resolves implicit :latest and fails with non-zero if missing.
if ! ollama show "$OUT_MODEL" >/dev/null 2>&1; then
    echo "❌ Model '${OUT_MODEL}' not found after create." >&2
    exit 1
fi

if ! ollama show "$OUT_MODEL" --modelfile >/dev/null 2>&1; then
    echo "❌ Model '${OUT_MODEL}' created but not inspectable with 'ollama show'." >&2
    exit 1
fi

# ---------- 6. Log effective parameters (traceability) ----------
echo ""
echo ">>> Effective parameters for '${OUT_MODEL}':"
ollama show "$OUT_MODEL" --modelfile \
    | awk '
        /^SYSTEM /  { sys=1 }
        sys         { print "    " $0 }
        /^"""$/ && sys { sys=0; next }
        /^(FROM|PARAMETER) / && !sys { print "    " $0 }
    ' \
    || true

echo ""
echo "✅ Model '${OUT_MODEL}' created successfully."
echo "   Run: ollama run ${OUT_MODEL} 'Configure Gi0/1 as access port in VLAN 10'"
