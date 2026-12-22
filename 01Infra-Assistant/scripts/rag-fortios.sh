#!/usr/bin/env bash
# rag-fortios.sh
# RAG local mínimo: búsqueda web (ddgs) + modelo local (Ollama).
# Uso:
#   ./rag-fortios.sh
#   ./rag-fortios.sh "tu pregunta" "modelo" "query"

set -euo pipefail

PREGUNTA="${1:-¿Qué significa el código de retorno -37 en FortiOS CLI?}"
MODELO="${2:-qwen2.5:3b}"
QUERY="${3:-site:docs.fortinet.com \"CLI error codes\" \"-37\"}"

uv run --with ollama --with ddgs python3 - "$PREGUNTA" "$MODELO" "$QUERY" <<'EOF'
import sys
import ollama
from ddgs import DDGS

pregunta = sys.argv[1]
modelo = sys.argv[2]
query = sys.argv[3]

# ── 1. Búsqueda web ─────────────────────────────────────────────
try:
    with DDGS() as ddgs:
        res = list(ddgs.text(query, max_results=5))
except Exception as e:
    print(f"⚠️  Error en la búsqueda DDG: {e}", file=sys.stderr)
    res = []

if not res:
    print("❌ No se encontraron resultados para la query:", query, file=sys.stderr)
    sys.exit(1)

contexto = "\n\n".join(
    f"{r.get('title', '')}\n{r.get('href', '')}\n{r.get('body', '')}"
    for r in res
)

# Truncado defensivo: evita desbordar el contexto de modelos 3B
MAX_CHARS = 6000
if len(contexto) > MAX_CHARS:
    contexto = contexto[:MAX_CHARS] + "\n...[truncado]"

print("=== RESULTADOS ENCONTRADOS ===\n")
print(contexto)
print()

# ── 2. Prompt estricto anti-alucinación ─────────────────────────
prompt = (
    "Eres un asistente técnico estricto. "
    "Responde en español usando ÚNICAMENTE información textual que aparezca en los fragmentos. "
    "Si el código '-37' no aparece explicado explícitamente en los fragmentos, "
    "responde exactamente: 'Los fragmentos encontrados no contienen la definición de -37.'\n\n"
    f"FRAGMENTOS:\n{contexto}\n\nPREGUNTA: {pregunta}"
)

# ── 3. Inferencia local ─────────────────────────────────────────
try:
    resp = ollama.chat(
        model=modelo,
        messages=[{"role": "user", "content": prompt}],
        options={"temperature": 0.1},  # baja temperatura = más determinista
    )
    print("=== RESPUESTA ===\n")
    print(resp["message"]["content"])
except Exception as e:
    print(f"❌ Error en Ollama: {e}", file=sys.stderr)
    sys.exit(1)
EOF
