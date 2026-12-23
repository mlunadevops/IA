#!/usr/bin/env bash
# rag-web.sh
# RAG local genérico y robusto: búsqueda web (ddgs multi-backend + Tavily opcional)
# + fetch HTML (requests) + extracción inteligente (BeautifulSoup) + Ollama.
#
# Uso:
#   ./rag-web.sh
#   ./rag-web.sh "pregunta" "modelo" "query" "termino"
#
# Variables de entorno opcionales:
#   TAVILY_API_KEY=tvly-...   # activa Tavily como fallback (1.000 créditos/mes gratis)
#
# Ejemplos:
#   ./rag-web.sh "¿Qué significa el error 0x8007052e en AD?" "qwen2.5:3b" "site:learn.microsoft.com 0x8007052e"
#   TAVILY_API_KEY=tvly-xxx ./rag-web.sh "¿Qué es el error 0x80070005?" "qwen2.5:3b" "0x80070005 Active Directory"

set -euo pipefail

PREGUNTA="${1:-¿Qué significa el código de retorno -37 en FortiOS CLI?}"
MODELO="${2:-qwen2.5:3b}"
QUERY="${3:-site:docs.fortinet.com \"CLI error codes\" \"-37\"}"
TERMINO="${4:-}"
TAVILY_API_KEY="${TAVILY_API_KEY:-}"

uv run --with ollama --with ddgs --with requests --with beautifulsoup4 \
  --with tavily-python \
  python3 - "$PREGUNTA" "$MODELO" "$QUERY" "$TERMINO" "$TAVILY_API_KEY" <<'EOF'
import sys
import re
import time
import os
import requests
import ollama
from ddgs import DDGS
from bs4 import BeautifulSoup

pregunta = sys.argv[1]
modelo = sys.argv[2]
query = sys.argv[3]
termino = sys.argv[4] if len(sys.argv) > 4 else ""
tavily_key = sys.argv[5] if len(sys.argv) > 5 else ""

# ── 0. Autodetectar término clave ───────────────────────────────
def detectar_termino(texto: str) -> str:
    patrones = [
        r"0x[0-9A-Fa-f]{4,8}",
        r"HRESULT\s*0x[0-9A-Fa-f]+",
        r"NTSTATUS\s*0x[0-9A-Fa-f]+",
        r"errno\s*\d+",
        r"error\s*\d+",
        r"CODE\s*\d+",
        r"-?\d{1,4}",
    ]
    for p in patrones:
        m = re.search(p, texto, re.IGNORECASE)
        if m:
            return m.group(0)
    return ""

if not termino:
    termino = detectar_termino(pregunta) or detectar_termino(query)

print(f"ℹ️  Término buscado en el contexto: {termino or '(no detectado)'}", file=sys.stderr)

# ── 1. Búsqueda web: ddgs multi-backend ─────────────────────────
print("=== BÚSQUEDA WEB (ddgs) ===", file=sys.stderr)
res = []

# Backends soportados por ddgs (orden de preferencia)
BACKENDS = ("yahoo", "google", "bing", "startpage", "yandex", "mojeek", "brave", "duckduckgo")

for backend in BACKENDS:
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

# ── 1b. Fallback a Tavily si ddgs falló y hay API key ───────────
if not res and tavily_key:
    print("=== FALLBACK A TAVILY ===", file=sys.stderr)
    try:
        from tavily import TavilyClient
        client = TavilyClient(api_key=tavily_key)
        tv = client.search(query, max_results=5, search_depth="basic")
        for r in tv.get("results", []):
            res.append({
                "title": r.get("title", ""),
                "href": r.get("url", ""),
                "body": r.get("content", ""),
            })
        if res:
            print(f"✅ Tavily devolvió {len(res)} resultados", file=sys.stderr)
        else:
            print("⚠️  Tavily devolvió 0 resultados", file=sys.stderr)
    except Exception as e:
        print(f"⚠️  Error en Tavily: {e}", file=sys.stderr)

if not res:
    print("❌ No se encontraron resultados en ningún backend (ddgs ni Tavily).", file=sys.stderr)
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
    for intento in range(1, 3):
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

    # 2a. Tabla que contiene el término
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

    # 2b. Término en el texto del body (líneas relevantes)
    body_text = soup.get_text("\n", strip=True)
    if termino and termino.lower() in body_text.lower():
        lineas = body_text.split("\n")
        for i, linea in enumerate(lineas):
            if termino.lower() in linea.lower():
                inicio = max(0, i - 1)
                fin = min(len(lineas), i + 3)
                contexto = "\n".join(lineas[inicio:fin])
                print("✅ Término encontrado en el texto del body (líneas relevantes)", file=sys.stderr)
                break
        if contexto:
            break

    # 2c. Sin término específico: primera tabla o body
    if not termino:
        tablas = soup.find_all("table")
        if tablas:
            filas = []
            for tr in tablas[0].find_all("tr"):
                celdas = [td.get_text(" ", strip=True) for td in tr.find_all(["th", "td"])]
                if celdas:
                    filas.append(" | ".join(celdas))
            contexto = "\n".join(filas)
            print("✅ Primera tabla extraída", file=sys.stderr)
            break
        elif body_text:
            contexto = body_text[:4000]
            print("✅ Texto del body extraído", file=sys.stderr)
            break

# 2d. Fallback a snippets
if not contexto:
    contexto = "\n\n".join(
        f"{r.get('title', '')}\n{r.get('href', '')}\n{r.get('body', '')}"
        for r in res
    )
    print("⚠️  Usando snippets como fallback", file=sys.stderr)

MAX_CHARS = 6000
if len(contexto) > MAX_CHARS:
    contexto = contexto[:MAX_CHARS] + "\n...[truncado]"

print("\n=== CONTEXTO EXTRAÍDO ===\n")
print(contexto)
print()

# ── 3. Prompt estricto parametrizado ────────────────────────────
if termino:
    prompt = (
        "Eres un asistente técnico. "
        "Responde en español usando ÚNICAMENTE información textual que aparezca en el contexto. "
        f"Busca cualquier mención de '{termino}' y su significado asociado "
        "(líneas como 'Error details:', 'Description:', 'Resolution:', etc.). "
        f"Si el término no aparece en el contexto, "
        f"responde exactamente: 'El contexto no contiene la definición de {termino}.'\n\n"
        f"CONTEXTO:\n{contexto}\n\nPREGUNTA: {pregunta}"
    )
else:
    prompt = (
        "Eres un asistente técnico. "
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
