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

# SYSTEM_PROMPT is parameterizable. Default = Cisco IOS-XE (Sentinel-NX domain).
SYSTEM_PROMPT="${SYSTEM_PROMPT:-You are a Cisco IOS-XE configuration assistant.
Output ONLY the raw configuration lines. No markdown fences, no explanations, no comments.
Do not invent values. Do not add commands that were not explicitly requested
(no 'no shutdown', no 'spanning-tree', no descriptions unless asked).
If a required value is missing, output exactly: MISSING_VALUE: <what is missing>}"

# ---------- 1. Verify Ollama is available and running ----------
if ! command -v ollama &>/dev/null; then
    echo "❌ Ollama is not installed. Run ollama.sh first." >&2
    exit 1
fi
if ! ollama list &>/dev/null; then
    echo "⚠️  Ollama service is not responding. Start it: sudo systemctl start ollama" >&2
    exit 1
fi

# ---------- 2. Verify the base model exists locally (offer to pull) ----------
if ! ollama list | grep -q "^${BASE_MODEL%:*}"; then
    echo "⚠️  Base model '${BASE_MODEL}' not found locally."
    read -rp "   Pull it now? [y/N]: " pull_now
    if [[ "$pull_now" =~ ^[Yy]$ ]]; then
        ollama pull "$BASE_MODEL"
    else
        echo "Aborted." >&2
        exit 1
    fi
fi

# ---------- 3. NUM_THREAD: dynamic default, explicit override ----------
CORES=$(nproc 2>/dev/null || echo 2)

if [ -z "${NUM_THREAD:-}" ]; then
    # Default: cores - 1 (leave 1 core for the OS/Ollama/network), min 1, max 8
    if [ "$CORES" -gt 1 ]; then
        NUM_THREAD=$(( CORES - 1 ))
    else
        NUM_THREAD=1
    fi
    if [ "$NUM_THREAD" -gt 8 ]; then
        NUM_THREAD=8
    fi
    echo ">>> NUM_THREAD not set; using dynamic default: ${NUM_THREAD} (detected cores: ${CORES})"
else
    # Explicit override: cap to available cores
    if [ "$NUM_THREAD" -gt "$CORES" ]; then
        echo "⚠️  NUM_THREAD=${NUM_THREAD} exceeds available cores (${CORES}). Capping to ${CORES}." >&2
        NUM_THREAD="$CORES"
    fi
    echo ">>> NUM_THREAD override: ${NUM_THREAD} (detected cores: ${CORES})"
fi

# ---------- 4. Build the Modelfile ----------
MODELFILE="$(mktemp /tmp/Modelfile.XXXXXX)"
trap 'rm -f "$MODELFILE"' EXIT

cat > "$MODELFILE" <<EOF
FROM ${BASE_MODEL}

SYSTEM """
${SYSTEM_PROMPT}
"""

PARAMETER temperature ${TEMP}
PARAMETER num_ctx ${NUM_CTX}
PARAMETER num_thread ${NUM_THREAD}
PARAMETER repeat_penalty ${REPEAT_PENALTY}
PARAMETER stop "\`\`\`"
PARAMETER stop "Explanation:"
EOF

echo ">>> Creating model '${OUT_MODEL}' from '${BASE_MODEL}'..."
ollama create "$OUT_MODEL" -f "$MODELFILE"

# ---------- 5. Verify the model was created and inspectable ----------
if ! ollama list | grep -q "^${OUT_MODEL}"; then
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
    | grep -E "^(FROM|SYSTEM|PARAMETER)" \
    | sed 's/^/    /' \
    || true

echo ""
echo "✅ Model '${OUT_MODEL}' created successfully."
echo "   Run: ollama run ${OUT_MODEL} 'Configure Gi0/1 as access port in VLAN 10'"
