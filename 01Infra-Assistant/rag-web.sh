#!/usr/bin/env bash
# rag-web.sh
# RAG local genérico y robusto: búsqueda web (ddgs) + fetch HTML (requests)
# + extracción inteligente (BeautifulSoup) + modelo local (Ollama).
#
# Uso:
#   ./rag-web.sh
#   ./rag-web.sh "pregunta" "modelo" "query" "termino"
#
# Ejemplos:
#   ./rag-web.sh "¿Qué significa el código -37 en FortiOS CLI?" "qwen2.5:3b" 'site:docs.fortinet.com "CLI error codes" "-37"'
#   ./rag-web.sh "¿Qué significa el error 0x8007052e en Active Directory?" "qwen2.5:3b" "site:learn.microsoft.com 0x8007052e Active Directory error"
#   ./rag-web.sh "¿Qué es el error 0x80070005?" "qwen2.5:3b" "site:learn.microsoft.com 0x80070005"

set -euo pipefail

PREGUNTA="${1:-¿Qué significa el código de retorno -37 en FortiOS CLI?}"
MODELO="${2:-qwen2.5:3b}"
QUERY="${3:-site:docs.fortinet.com \"CLI error codes\" \"-37\"}"
TERMINO="${4:-}"

uv run --with ollama --with ddgs --with requests --with beautifulsoup4 \
  python3 - "$PREGUNTA" "$MODELO" "$QUERY" "$TERMINO" <<'EOF'
import sys
import re
import time
import requests
import ollama
from ddgs import DDGS
from bs4 import BeautifulSoup

pregunta = sys.argv[1]
modelo = sys.argv[2]
query = sys.argv[3]
termino = sys.argv[4] if len(sys.argv) > 4 else ""

# ── 0. Autodetectar término clave si no se pasó ─────────────────
def detectar_termino(texto: str) -> str:
    patrones = [
        r"0x[0-9A-Fa-f]{4,8}",         # 0x8007052e
        r"HRESULT\s*0x[0-9A-Fa-f]+",   # HRESULT 0x...
        r"NTSTATUS\s*0x[0-9A-Fa-f]+",  # NTSTATUS 0x...
        r"errno\s*\d+",                # errno 13
        r"error\s*\d+",                # error 500
        r"CODE\s*\d+",                 # CODE 123
        r"-?\d{1,4}",                  # -37, 61, 500
    ]
    for p in patrones:
        m = re.search(p, texto, re.IGNORECASE)
        if m:
            return m.group(0)
    return ""

if not termino:
    termino = detectar_termino(pregunta) or detectar_termino(query)

print(f"ℹ️  Término buscado en el contexto: {termino or '(no detectado)'}", file=sys.stderr)

# ── 1. Búsqueda web con múltiples backends ──────────────────────
print("=== BÚSQUEDA WEB ===", file=sys.stderr)
res = []
for backend in ("yahoo", "bing", "google"):
    try:
        with DDGS() as ddgs:
            res = list(ddgs.text(query, max_results=5, backend=backend))
        if res:
            print(f"✅ Backend '{backend}' devolvió {len(res)} resultados", file=sys.stderr)
            break
        else:
            print(f"⚠️  Backend '{backend}' devolvió 0 resultados", file=sys.stderr)
    except Exception as e:
        print(f"⚠️  Error en backend '{backend}': {e}", file=sys.stderr)

if not res:
    print("❌ No se encontraron resultados en ningún backend.", file=sys.stderr)
    sys.exit(1)

for i, r in enumerate(res, 1):
    print(f"  [{i}] {r.get('title', '')}\n      {r.get('href', '')}", file=sys.stderr)

# ── 2. Iterar sobre URLs hasta encontrar el término ─────────────
contexto = ""
headers = {
    "User-Agent": "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
                  "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
    "Accept-Language": "en-US,en;q=0.9,es;q=0.8",
}

for idx, r in enumerate(res, 1):
    url = r.get("href", "")
    if not url:
        continue
    print(f"\n=== FETCH HTML [{idx}/{len(res)}]: {url} ===", file=sys.stderr)

    html = ""
    for intento in range(1, 3):  # hasta 2 intentos por URL
        try:
            resp = requests.get(url, headers=headers, timeout=30)
            resp.raise_for_status()
            html = resp.text
            print(f"✅ HTTP {resp.status_code}, {len(html)} bytes (intento {intento})", file=sys.stderr)
            break
        except Exception as e:
            print(f"⚠️  Error en requests (intento {intento}): {e}", file=sys.stderr)
            time.sleep(1)

    if not html:
        continue

    soup = BeautifulSoup(html, "html.parser")
    for tag in soup(["script", "style", "nav", "footer", "header"]):
        tag.decompose()

    # 2a. Buscar tabla que contenga el término
    tabla_elegida = None
    if termino:
        for t in soup.find_all("table"):
            if termino.lower() in t.get_text().lower():
                tabla_elegida = t
                break

    if tabla_elegida is not None:
        filas = []
        for tr in tabla_elegida.find_all("tr"):
            celdas = [td.get_text(" ", strip=True) for td in tr.find_all(["th", "td"])]
            if celdas:
                filas.append(" | ".join(celdas))
        contexto = "\n".join(filas)
        print("✅ Tabla encontrada con el término", file=sys.stderr)
        break

    # 2b. Si no hay tabla con el término, buscar en el texto del body
    body_text = soup.get_text("\n", strip=True)
    if termino and termino.lower() in body_text.lower():
        # Extraer un fragmento alrededor del término
        pos = body_text.lower().find(termino.lower())
        inicio = max(0, pos - 800)
        fin = min(len(body_text), pos + 800)
        contexto = body_text[inicio:fin]
        print("✅ Término encontrado en el texto del body", file=sys.stderr)
        break

    # 2c. Si no hay término, usar la primera tabla o el body
    if not termino:
        tablas = soup.find_all("table")
        if tablas:
            filas = []
            for tr in tablas[0].find_all("tr"):
                celdas = [td.get_text(" ", strip=True) for td in tr.find_all(["th", "td"])]
                if celdas:
                    filas.append(" | ".join(celdas))
            contexto = "\n".join(filas)
            print("✅ Primera tabla extraída (sin término específico)", file=sys.stderr)
            break
        elif body_text:
            contexto = body_text[:4000]
            print("✅ Texto del body extraído (sin término específico)", file=sys.stderr)
            break

# 2d. Fallback: si ninguna URL funcionó, usar snippets de DDGS
if not contexto:
    contexto = "\n\n".join(
        f"{r.get('title', '')}\n{r.get('href', '')}\n{r.get('body', '')}"
        for r in res
    )
    print("⚠️  Usando snippets de DDGS como fallback", file=sys.stderr)

MAX_CHARS = 6000
if len(contexto) > MAX_CHARS:
    contexto = contexto[:MAX_CHARS] + "\n...[truncado]"

print("\n=== CONTEXTO EXTRAÍDO ===\n")
print(contexto)
print()

# ── 3. Prompt estricto parametrizado ────────────────────────────
if termino:
    prompt = (
        "Eres un asistente técnico estricto. "
        "Responde en español usando ÚNICAMENTE información textual que aparezca en el contexto. "
        f"Si el término '{termino}' no aparece explicado explícitamente en el contexto, "
        f"responde exactamente: 'El contexto no contiene la definición de {termino}.'\n\n"
        f"CONTEXTO:\n{contexto}\n\nPREGUNTA: {pregunta}"
    )
else:
    prompt = (
        "Eres un asistente técnico estricto. "
        "Responde en español usando ÚNICAMENTE información textual que aparezca en el contexto. "
        "Si la pregunta no puede responderse con el contexto, "
        "responde exactamente: 'El contexto no contiene la respuesta.'\n\n"
        f"CONTEXTO:\n{contexto}\n\nPREGUNTA: {pregunta}"
    )

# ── 4. Inferencia local ─────────────────────────────────────────
try:
    resp = ollama.chat(
        model=modelo,
        messages=[{"role": "user", "content": prompt}],
        options={"temperature": 0.1},
    )
    print("=== RESPUESTA ===\n")
    print(resp["message"]["content"])
except Exception as e:
    print(f"❌ Error en Ollama: {e}", file=sys.stderr)
    sys.exit(1)
EOF
