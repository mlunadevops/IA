# TECHNICAL LOG & AUTOMATION ENGINEERING GUIDE

## Infraestructure Assistant
**CCNP Miguelangel Luna**

---

¡Adiós al código! Entrena modelos de IA profesionales con Unsloth Studio:

https://unsloth.ai/docs/desktop

tool calling confiable + obediencia estricta a esquemas JSON

## CONTENIDOS (PROMPT POR CADA SEMANA):

| Case | Title | Description |
| :--- | :--- | :--- |
| **01** | [Week 1](./resources/masterpr.md/) | Master Prompt |


4B–8B en lugar de 1B

3B–4B (Core I56ta Gen 12 Ram)

[Herramientas Terraform](https://spacelift.io/blog/terraform-tools)

## 1. Introduction and Theoretical Framework

[Hugging Face](https://huggingface.co/): **"GitHub de la IA"**— repo de modelos preentrenados, conjuntos de datos y aplicaciones. 

[LM Studio](https://lmstudio.ai/): App descarga, gestiona y ejecutar LLM de forma local.

Modelos **Pre-entrenados**:

[eduard76/team-leader-mistral-7b](https://huggingface.co/eduard76/team-leader-mistral-7b): Entornos Cisco (análisis de incidentes, troubleshooting)

(Qwen3-8B y Qwen3-14B) ya vienen completamente pre-entrenados y listos para usar.

**tool calling confiable + obediencia estricta a esquemas JSON**

## 2. Topology and Architect:

```text
          Usuario
              │
              ▼
         Chat Web UI
              │
              ▼
        FastAPI Backend
              │
              ▼
          Ollama LLM
              │
      ┌───────┼────────┐
      │       │        │
      ▼       ▼        ▼
   MCP      MCP      MCP
 Proxmox   Zabbix   Wazuh
 Server    Server   Server
      │       │        │
      ▼       ▼        ▼
   APIs    APIs    APIs
```

**RAG (Retrieval-Augmented Generation):** Técnica de IA que conecta un (LLM) con fuentes de información externas antes de responder, para que no dependa solo de lo que memorizó al entrenarse

## 3. IMPLEMENTATION:

**Semana 1:**  

**1.1) Estructura:**

```text
Proxmox
│
├── VM 1: Ollama
├── VM 2: FastAPI
└── Proxmox API
```

Tasks:

```text
Ubuntu 24.04
Docker
Python
Ollama
```

Saber los IA local compatibles con el PC, con el siguiente **repo**:

https://github.com/AlexsJones/llmfit/

1) Instalar **Git:**

```text
apt update && apt install -y git
git --version
```

2) Clonar **repositorio:**

```text
git clone https://github.com/AlexsJones/llmfit.git
cd llmfit
cargo build --release
# binary is at target/release/llmfit
```

3) Correr **app:**

```text
llmfit          # interactive TUI: your hardware, every model, ranked
```

3) Comandos **app:**

```text
# Print hardware telemetry and recommended models to standard output
llmfit recommend

# Output system profile and recommendations in raw JSON format
llmfit recommend --json

# Estimate SSD capacity for keeping three runnable models
llmfit storage --keep 3 --selection largest --json

# Start the native HTTP API server
llmfit serve --host 0.0.0.0 --port 8787
```


## 3. INSTALAR LXC:

**3.1) Instalar LXC:**

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/01lxcreation.sh)"
```

## 4. INSTALAR MOTOR (OLLAMA):

![Instalar Ollama](images1/ollama.svg)

**3.1) Instalar Ollama:**

El siguiente script **(ollama.sh)** te da opciones de instalacion de **SLM** compatibles con **UNSLOTH:** 

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/ollama.sh)"
```
Opcional **desinstalar ollama**:

El siguiente script **(ollamaunistall.sh)** te da opciones de desinstalacion de **SLM** compatibles con **UNSLOTH:** 

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/ollamaunistall.sh)"
```

El siguiente Ollama **tune in Proxmox**: script **(ollamatune.sh)** te da opciones de tunning **SLM:**  

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/ollamatune.sh)"
```

Exponer **Ollama en red local**:

El siguiente script te expone **(exponerollamaredlocal.sh)** el modelo en la red local:  

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/exponerollamaredlocal.sh)"
```

## 4. DESCARGAR MODELO (SLM):

**4.1) Descargar, instalar y ver modelos instalados:**

![Model Install](images1/modelinstall.svg)

El siguiente script te da opciones de instalacion de **SLM** compatibles con **UNSLOTH** 

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/modelinstall.sh)"
```

**4.2) **Publicar el SLM, en la red local:****

Una vez instalado vamos a publicar el SLM en la **red local**.

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/start_vm_engine.sh)"
```

 Publicar el modelo, este caso de ejemplo **(llama3.2:8b)** de forma manual:

```text
./start_vm_engine.sh ollama llama3.2:8b
```

## 5. ENTRENAR AL MODELO:

1) Entra a los notebooks oficiales de **Unsloth**:
  
https://github.com/unslothai/notebooks

2) Elige el notebook correspondiente al modelo que quieras entrenar, por ejemplo:

   **Llama-3.2-3B-Instruct** o **Qwen2.5-7B-Instruct**


Entrenar el **modelo**:

-   **Google Colab:** Hasta 12 horas, por sesion.
-   **Kaggle:** 30  horas semanales.


## 6. APLICAR RAG AL MODELO:

1) Instala https://anythingllm.com/download.

2) Configura Anythingllm y apuntalo a tu LLM:

2.1) Configurar el proveedor de LLM 

![Configuing Anything LLM 1](images/Anythingllm.png)

2.2) Configurar el embededed, pero antes instalarlo en el servidor OLLAMA:

```text
ollama pull nomic-embed-text
```



![Configuing Anything LLM 2](images/Anythingllm1.png)

3) 





```text
Usuario pregunta
    ↓
[RAG] Recuperar fragmentos relevantes de documentación oficial de FortiOS
    ↓
[LLM] Generar comandos basándose en la documentación recuperada (no desde memoria)
    ↓
[Guard] Verificación programática: ¿la sintaxis es válida? ¿el comando existe?
    ↓
    ├─ Pasa → Salida (con número de versión y fuente de documentación)
    └─ No pasa → Devolver diagnóstico de error + reintentar (máx. 2 veces)
```
 
 Pasos de implementacion especificos:
 
 1) Construir una base de conocimiento RAG de documentación:

    Buscar proyectos de código abierto que hacen esto, ej,: **fortinet-docs-mcp** rastrea e indexa la referencia CLI de **FortiOS 7.6.4**

1.1) Rastrear la documentación oficial de CLI de FortiOS de tu versión (7.4.4) (docs.fortinet.com).

1.2) Indexar en una base de datos vectorial **(ChromaDB o SQLite)**.

1.3) Al hacer una pregunta, primero recuperar los fragmentos de comandos relevantes.

2) Agregar guard de verificación programática: verificar la sintaxis, objetos y versiones.

```text
def guard_fortios_command(cmd, target_version="7.4.4"):
    # 1. Verificar si el objeto existe
    if not object_exists_in_docs(cmd.object):
        return False, f"Objeto {cmd.object} no existe en FortiOS {target_version}"
    
    # 2. Verificar si el parámetro existe
    for param in cmd.params:
        if not param_exists_in_docs(cmd.object, param):
            return False, f"Parámetro {param} no existe en {cmd.object}"
    
    # 3. Verificar disponibilidad de versión
    if cmd.min_version > target_version:
        return False, f"Este comando requiere FortiOS {cmd.min_version}+"
    
    return True, "OK"
```

3)  Bucle de reparación (máximo 2 reintentos): Cuando el guard falla, devolver el diagnóstico de error al modelo, permitir que corrija. La investigación demuestra que el bucle de reparación tiene una tasa de éxito del 73.3% en la primera reparación de esquemas complejos

```text
El comando que generaste tiene los siguientes problemas:
- Objeto `config ssl ssh profile` no existe. El objeto correcto es `config firewall ssl-ssh-profile`.
- El parámetro `set ssl-inspection disable` no existe en el perfil `ssl-ssh-profile`.
Por favor, corrige según la documentación oficial.
```

4)   Salida obligatoria con citas y separación de "recomendaciones":

```text
## Comandos de verificación (de la documentación oficial)
Fuente: FortiOS 7.4 CLI Reference, sección firewall ssl-ssh-profile
[S1] `show full-configuration firewall ssl-ssh-profile "deep-inspection"`

## Hipótesis y recomendaciones (generadas por IA, requieren verificación)
Según los logs, la causa más probable es...
```

Capa RAG: usa RAGBench (Ollama + sqlite/chroma, modo offline) o AIAR (con LLM-as-judge + grounding loop)

Capa de verificación: escribe tu propia verificación de sintaxis CLI. La fuente de datos es tu documentación CLI rastreada (parseada en lista de objetos + parámetros), implementación en Python:

Verificar si el objeto existe

Verificar si el parámetro existe

Verificar compatibilidad de versión

Bucle de reparación: usa el Verdict de AIAR o implementación propia, máximo 2-3 reintentos, si falla rechazar y pasar a revisión manual

Salida con citas: fuerza al LLM a generar source_id para cada comando, verifica que el source_id existe en el almacén de documentos
   

**6.1) Instalar llm:** Herramienta CLI para hablar con el modelo desde la terminal. Conecta con proveedores de LLM (OpenAI, Ollama, Anthropic…) y herramientas (búsqueda web). Al hacer una pregunta, el **llm** decide si necesita buscar en internet, ejecuta la consulta en la web y redacta la respuesta validada

Script (**install-llm-guided.sh**) Instala **llm** con el conector **llm-ollama** y un plugin de búsqueda web **(como Tavily, Brave Search , Exa, DuckDuckGo MCP, websift MCP, etc)**. Proceso del script

```text
install-llm-guided.sh
├── Instala llm (pipx)
├── Instala llm-ollama (conector)
├── Instala llm-tools-mcp (Instala MCP)
└── Crea mcp.json (DuckDuckGo/Brave/websift/free-search)
```

**Script:**

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/install-llm-guided.sh)"
```

**6.2)** Script **rag-smoke-test.sh** prueba la conexion con el **MCP:**  instalado con el script **install-llm-guided.sh**:

```text
rag-smoke-test.sh
├── Verifica llm --version (repara si corrupto)
├── Verifica Ollama (curl /api/tags)
├── Verifica plugins (reinstala si faltan)
├── Verifica uvx (instala si falta)
├── Verifica mcp.json (valida JSON y arranque del MCP)
├── Lista modelos con tools (selección numerada)
└── Ejecuta tool call real con aprobación interactiva (y + Enter)
```

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/rag-smoke-test.sh)"
```

Script orquestador:

```text
#!/usr/bin/env bash
# setup-rag.sh
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

"$SCRIPT_DIR/install-llm-guided.sh"
"$SCRIPT_DIR/rag-smoke-test.sh"
```

Así tienes lo mejor de ambos mundos:

Instalador para setup inicial (una vez).

Smoke test para validar/reparar cuando quieras.

Orquestador para hacer todo de una vez si estás provisionando una máquina nueva.


------------------------------------------------------------------------------------------------------------------------


**6.3)** Hay 2 formas de interactuar para RAG:

1) Camino A — **Usar ddgs + ollama directamente** (como el siguiente script):

**Ventajas:** funciona, no depende de MCP, control total sobre la query, fácil de depurar.

**Desventajas:** no usa llm ni los plugins; cada vez que quieras correr una pregunta tienes que lanzar el script Python.

**Recomendación:** guárdalo como rag-fortinet.py y úsalo como fallback cuando MCP falle.

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/rag-fortios.sh)"
```
Busqueda general:

El script **rag-web.sh** es genérico y funcional:

✅ Funciona para FortiOS (-37 → Permission denied)

✅ Funciona para Active Directory (0x8007052e → The user name or password is incorrect)

✅ Autodetecta el término clave en la pregunta/query

✅ Itera sobre URLs hasta encontrar el que contiene el término

✅ Usa requests (evita bloqueo de filtro de red)

✅ Prueba múltiples backends de búsqueda (yahoo, bing, google)

✅ Responde en español sin alucinar (se ciñe al contexto)

✅ Funciona con qwen2.5:3b (rápido) y qwen3:4b (mejor razonamiento, con /no_think)

El pipeline RAG local está completo y validado para cualquier tema documentado en tablas o páginas web accesibles.

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/rag-web.sh)"
```

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/rag-web1.sh)"
```

PROMPT:

```text
# Uso:
#   ./rag-web1.sh "¿Qué significa X?" "qwen2.5:3b" "X Y Z" "X"

PREGUNTA="$1"
QUERY="${2:-$PREGUNTA}"
TERMINO="${3:-}"

./rag-web1.sh "$PREGUNTA" "qwen2.5:3b" "$QUERY" "$TERMINO"
```

O más simple, si solo quieres pasar la pregunta y dejar que el script autodetecte el término y use la pregunta como query:

```text
./rag-web1.sh "¿Qué significa el error 0x8007052e en Active Directory?"
```

2) Camino B — **Arreglar el MCP para que use ddgs en lugar de duckduckgo-mcp-server:**
   
El problema del MCP es que duckduckgo-mcp-server usa httpx/curl_cffi y DuckDuckGo bloquea su patrón. ddgs usa otra librería (primp/curl_cffi con rotación). Puedes:

Buscar un MCP server basado en ddgs. Existen alternativas como mcp-duckduckgo-search que internamente usan ddgs en vez de httpx.

Cambiar a Brave Search MCP (no bloquea datacenters, requiere API key gratis).

Escribir un MCP server propio de 50 líneas que envuelva ddgs — trivial si ya tienes el script funcionando.










Crear el archivo **(web_search.py)**:

```text
cat << 'EOF' > ~/web_search.py
def buscar_web(consulta: str) -> str:
    """Busca información actualizada en internet usando DuckDuckGo."""
    try:
        from duckduckgo_search import DDGS

        with DDGS() as ddgs:
            resultados = list(ddgs.text(consulta, max_results=5))

        if not resultados:
            return "No se encontraron resultados."

        salida = []
        for r in resultados:
            salida.append(f"Título: {r.get('title')}\nURL: {r.get('href')}\nResumen: {r.get('body')}\n")
        return "\n---\n".join(salida)
    except Exception as e:
        return f"Error al buscar en DuckDuckGo: {type(e).__name__}: {e}"
EOF
```

**5.2) Usar un agente de consola con **MCP (Model Context Protocol)**.

Puedes conectar Ollama a un cliente ligero en terminal (como OpenCode, Goose o scripts con la librería oficial de Python ollama) vinculado a un servidor MCP de búsqueda (por ejemplo, **DuckDuckGo** **MCP** o **Brave Search MCP**, ambos gratuitos):

```text
ollama serve
ollama pull qwen3:8b
```

2. Conecta un servidor **MCP de búsqueda:**

Los MCP suelen ejecutarse vía stdio (por ejemplo con npx o uvx). El flujo de configuración en un cliente MCP se ve así (ajusta el paquete según el servidor que elijas, p. ej. DuckDuckGo MCP o Brave Search MCP):

Este script se utiliza para instalar el gestor de versiones de Node.js (nvm) y, basándose en él, instalar la versión LTS (soporte a largo plazo) de Node.js,

**Node.js:** Entorno de ejecución de JavaScript del lado del servidor, que permite ejecutar JavaScript fuera del navegador,  para construir aplicaciones web de alto rendimiento y escalables, y diversos servicios de red


```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/installnodejs.sh)"
```


```text
curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.1/install.sh | bash
source ~/.bashrc
nvm install --lts
node -v && npx -v
```

inicia un servidor MCP (Model Context Protocol) de búsqueda en DuckDuckGo, utilizado para proporcionar a clientes MCP (como Claude Desktop) capacidades de búsqueda web y extracción de contenido de páginas web.

```text
uvx duckduckgo-mcp-server
```

opencode.json exacto para usar Ollama y este servidor uvx duckduckgo-mcp-server en ollama-lxc.

```text
mkdir -p ~/.config/opencode
nano ~/.config/opencode/opencode.json
```

Contenido del opencode.json:

```text
cat <<'EOF' > ~/.config/opencode/opencode.json
{
  "$schema": "https://opencode.ai/config.json",
  "provider": {
    "ollama": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "Ollama (local)",
      "options": {
        "baseURL": "http://localhost:11434/v1"
      },
      "models": {
        "qwen3:8b": {
          "name": "Qwen 3 8B"
        }
      }
    }
  },
  "model": "ollama/qwen3:8b",
  "mcp": {
    "web-search": {
      "type": "local",
      "command": [
        "/home/mluna/.local/bin/uvx",
        "duckduckgo-mcp-server"
      ],
      "enabled": true
    }
  }
}
EOF
```


Instalar opencode:

```text
curl -fsSL https://opencode.ai/install | bash
source ~/.bashrc
opencode --version
```

![Instalar Ollama](images/mcp.png)



## 6. CREAR ENTORNO VIRTUAL Y ACTIVARLO:

![Entorno Vritual](images1/environment.svg)


**Un entorno virtual:** es una carpeta aislada **(sandbox de dependencias, no un sandbox de seguridad)**,  que contiene:

**1)** Su propio intérprete de Python.

**2)** Su propio pip (versión 26.3.1, independiente del pip del sistema).

**3)** Sus propios paquetes instalados (FastAPI, Uvicorn, Requests y sus 21 dependencias).

**Nota**: en este proyecto el ambiente virtual lo creamos en la carpeta **~/ai-infra-assistant/**.

Todo lo creamos con este **script:**

**5.1)** Script crea directorio **ai-infra-assistant/**, el  **venv**, actualiza el  **pip**, instala **fastapi.**, **uvicorn** y **requests.**

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/environment.sh)"
```

**Nota:** El entorno virtual esta guardado en el archivo **requirements.txt**, dentro de la carpeta **ai-infra-assistant/.**

Como entrar al entorno virtual **(venv):**

```
cd ~/ai-infra-assistant
source venv/bin/activate
```

```
ai-infra-assistant/
│
├── app/
│   ├── main.py
│   ├── ollama_client.py
│   └── schemas.py
│
├── requirements.txt
│
├── Dockerfile
│
├── docker-compose.yml
│
└── README.md
```

## 6. DEFINIR MODELO DE DATOS schemas.py:

**6.1)** Creacion de plantilla de datos define cómo deben verse los datos que un cliente (por ejemplo, un navegador o una app) envía a tu API.

```bash
from pydantic import BaseModel

class QuestionRequest(BaseModel):
    question: str
```

## 9. Crear ollama_client.py:

Este archivo **ollama_client.py** es el "puente" o cliente que conecta tu aplicación de FastAPI con el modelo de lenguaje (LLM) que se ejecuta localmente a través de Ollama. Creamos este módulo para que se encargue exclusivamente de hablar con la IA.


```bash
import requests

OLLAMA_URL = "http://localhost:11434/api/generate"

def ask_ollama(question):

    payload = {
        "model": "qwen2.5:7b",
        "prompt": question,
        "stream": False
    }

    response = requests.post(
        OLLAMA_URL,
        json=payload,
        timeout=120
    )

    result = response.json()

    return result["response"]
```

## 10. Crear main.py:

**schemas.py:** se encarga de decir: "Los datos deben verse así".

**ollama_client.py:** se encarga de decir: "Así es como hablo con la IA".

**main.py (este código):** se encarga de decir: "Así es como expongo todo esto en internet a través de URLs".


```bash
from fastapi import FastAPI

from schemas import QuestionRequest
from ollama_client import ask_ollama

app = FastAPI(
    title="AI Infrastructure Assistant",
    version="1.0"
)

@app.get("/")
def root():

    return {
        "status": "running"
    }

@app.post("/ask")
def ask(data: QuestionRequest):

    answer = ask_ollama(
        data.question
    )

    return {
        "question": data.question,
        "answer": answer
    }
```


## 11. Activar el entorno y probarlo:

```bash
source venv/bin/activate
```

```bash
uvicorn main:app --host 0.0.0.0 --port 8000 --reload
```

![Consultar API](images/03askIA.png)

En este punto hemos hecho lo siguiente:

✅ Ubuntu Server.

✅ Python Virtual Environment.

✅ Ollama.

✅ Qwen2.5:7B.

✅ FastAPI.

✅ Uvicorn.

✅ API escuchando en puerto 8000


curl http://127.0.0.1:8000/health

---------------------------------------------------------------------------------

## ENTRENAR EL MODELO:

Entrenar tu SLM con Unsloth gratis en Google Colab es rápido (toma unos 15 a 25 minutos para un modelo de 3B) y te permite exportar el archivo .gguf listo para pasarlo por scp a tu pvethinkpad con Ollama.

**Paso 1:** Activar la GPU gratuita en Google Colab
Entra a https://colab.research.google.com/ y crea un Nuevo cuaderno (New notebook).

En el menú superior ve a Entorno de ejecución (Runtime) → Cambiar tipo de entorno de ejecución (Change runtime type).

Selecciona GPU T4 (es la GPU gratuita de 15 GB de VRAM que incluye Colab) y haz clic en Guardar.

**Paso 1:**

```bash
%%capture
import os
if "COLAB_" not in "".join(os.environ.keys()):
    !pip install unsloth
else:
    !pip install --no-deps bitsandbytes accelerate xformers==0.0.29.post3 peft trl triton cut_cross_entropy unsloth_zoo
    !pip install sentencepiece protobuf "datasets>=3.4.1" huggingface_hub hf_transfer
    !pip install --no-deps unsloth
```

![Consultar API](images/01Steptone.png)

**Paso 2:**


```bash
from unsloth import FastLanguageModel
import torch

max_seq_length = 2048
dtype = None
load_in_4bit = True

model, tokenizer = FastLanguageModel.from_pretrained(
    model_name="unsloth/Qwen2.5-Coder-3B-Instruct-bnb-4bit",
    max_seq_length=max_seq_length,
    dtype=dtype,
    load_in_4bit=load_in_4bit,
)

model = FastLanguageModel.get_peft_model(
    model,
    r=16,
    target_modules=["q_proj", "k_proj", "v_proj", "o_proj",
                    "gate_proj", "up_proj", "down_proj"],
    lora_alpha=16,
    lora_dropout=0,
    bias="none",
    use_gradient_checkpointing="unsloth",
    random_state=3407,
)
```

------------------------------------------------------------------------------------------------------------------------------------------



**4.2) Descargar, correr modelo y ver modelos instalados:**

```text
ollama list
```

**4.3)** Apagar:

```bash
ollama stop qwen2.5:7b
ollama stop phi3.5
```

**4.4)** Borrar:

```bash
ollama rm phi3.5
ollama rm qwen2.5:7b
```

**4.5)** Para listar que modelos estan instalados:

```bash
ollama list
```
