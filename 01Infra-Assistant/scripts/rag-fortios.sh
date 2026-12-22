#!/usr/bin/env bash
# rag-fortios.sh
# RAG local: búsqueda web (ddgs con backend bing/yahoo) + renderizado JS (Playwright)
# + auto-instalación de Chromium si falta + modelo local (Ollama).
#
# Uso:
#   ./rag-fortios.sh
#   ./rag-fortios.sh "tu pregunta" "modelo" "query"

set -euo pipefail

PREGUNTA="${1:-¿Qué significa el código de retorno -37 en FortiOS CLI?}"
MODELO="${2:-qwen2.5:3b}"
QUERY="${3:-site:docs.fortinet.com \"CLI error codes\" \"-37\"}"

# ─────────────────────────────────────────────────────────────
# 0. Asegurar Chromium para Playwright (con dependencias)
# ─────────────────────────────────────────────────────────────
echo "=== VERIFICANDO PLAYWRIGHT / CHROMIUM ===" >&2

# Comprobar si Playwright ya tiene un navegador instalado en la caché
PLAYWRIGHT_CACHE="${PLAYWRIGHT_BROWSERS_PATH:-$HOME/.cache/ms-playwright}"
CHROMIUM_FOUND=0
if [ -d "$PLAYWRIGHT_CACHE" ]; then
    # Buscar cualquier ejecutable de chromium headless o chromium
    if find "$PLAYWRIGHT_CACHE" -maxdepth 3 -type f \( -name "chrome-headless-shell" -o -name "chrome" -o -name "headless_shell" \) 2>/dev/null | grep -q .; then
        CHROMIUM_FOUND=1
    fi
fi

if [ "$CHROMIUM_FOUND" -eq 1 ]; then
    echo "✅ Chromium ya está instalado en $PLAYWRIGHT_CACHE" >&2
else
    echo "⚠️  Chromium no encontrado. Instalando con Playwright..." >&2

    # Instalar el binario de Chromium
    if ! uv run --with playwright playwright install chromium; then
        echo "❌ Falló 'playwright install chromium'. Intentando con timeout extendido..." >&2
        PLAYWRIGHT_DOWNLOAD_CONNECTION_TIMEOUT=120000 uv run --with playwright playwright install chromium || {
            echo "❌ No se pudo descargar Chromium. Se usará el fallback de snippets." >&2
        }
    fi

    # Instalar dependencias del sistema (requiere sudo; si no hay, avisar)
    if command -v sudo &>/dev/null; then
        echo "ℹ️  Instalando dependencias del sistema para Chromium (puede pedir contraseña)..." >&2
        if ! sudo -n uv run --with playwright playwright install-deps chromium 2>/dev/null; then
            # Si sudo -n falla (sin NOPASSWD), intentar con sudo normal (pedirá contraseña)
            uv run --with playwright playwright install-deps chromium || \
                echo "⚠️  No se pudieron instalar las dependencias del sistema; Playwright podría fallar." >&2
        fi
    else
        echo "⚠️  sudo no disponible; omitiendo install-deps. Si Playwright falla, instala manualmente las libs." >&2
    fi

    # Re-verificar
    if [ -d "$PLAYWRIGHT_CACHE" ] && find "$PLAYWRIGHT_CACHE" -maxdepth 3 -type f \( -name "chrome-headless-shell" -o -name "chrome" -o -name "headless_shell" \) 2>/dev/null | grep -q .; then
        echo "✅ Chromium instalado correctamente." >&2
    else
        echo "⚠️  Chromium sigue sin aparecer; el script usará el fallback de snippets." >&2
    fi
fi

# ─────────────────────────────────────────────────────────────
# 1. Ejecutar Python con uv (ddgs + Playwright + Ollama)
# ─────────────────────────────────────────────────────────────
uv run --with ollama --with ddgs --with playwright --with beautifulsoup4 python3 - "$PREGUNTA" "$MODELO" "$QUERY" <<'EOF'
import sys
import ollama
from ddgs import DDGS
from playwright.sync_api import sync_playwright
from bs4 import BeautifulSoup

pregunta = sys.argv[1]
modelo = sys.argv[2]
query = sys.argv[3]

# ── 1. Búsqueda web con backend bing (fallback yahoo) ───────────
print("=== BÚSQUEDA WEB ===", file=sys.stderr)
res = []
for backend in ("bing", "yahoo"):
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
    print("❌ No se encontraron resultados en ningún backend (bing, yahoo).", file=sys.stderr)
    sys.exit(1)

for i, r in enumerate(res, 1):
    print(f"  [{i}] {r.get('title', '')}\n      {r.get('href', '')}", file=sys.stderr)

# ── 2. Renderizar la primera URL de Fortinet con Playwright ─────
url = res[0].get("href", "")
print(f"\n=== RENDERIZANDO CON PLAYWRIGHT: {url} ===", file=sys.stderr)

html = ""
try:
    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)
        page = browser.new_page()
        page.goto(url, wait_until="networkidle", timeout=30000)
        try:
            page.wait_for_selector("table", timeout=10000)
        except Exception:
            pass
        html = page.content()
        browser.close()
except Exception as e:
    print(f"⚠️  Error en Playwright: {e}", file=sys.stderr)

# ── 3. Extraer texto de la tabla (o del body si no hay tabla) ───
contexto = ""
if html:
    soup = BeautifulSoup(html, "html.parser")
    for tag in soup(["script", "style", "nav", "footer", "header"]):
        tag.decompose()

    tabla = soup.find("table")
    if tabla:
        filas = []
        for tr in tabla.find_all("tr"):
            celdas = [td.get_text(" ", strip=True) for td in tr.find_all(["th", "td"])]
            if celdas:
                filas.append(" | ".join(celdas))
        contexto = "\n".join(filas)
        print("✅ Tabla extraída correctamente", file=sys.stderr)
    else:
        contexto = soup.get_text("\n", strip=True)
        print("⚠️  No se encontró tabla; usando texto del body", file=sys.stderr)
else:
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

# ── 4. Prompt estricto anti-alucinación ─────────────────────────
prompt = (
    "Eres un asistente técnico estricto. "
    "Responde en español usando ÚNICAMENTE información textual que aparezca en el contexto. "
    "Si el código solicitado no aparece explicado explícitamente en el contexto, "
    "responde exactamente: 'El contexto no contiene la definición solicitada.'\n\n"
    f"CONTEXTO:\n{contexto}\n\nPREGUNTA: {pregunta}"
)

# ── 5. Inferencia local ─────────────────────────────────────────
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
