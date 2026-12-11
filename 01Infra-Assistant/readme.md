# TECHNICAL LOG & AUTOMATION ENGINEERING GUIDE

## Infraestructure Assistant
**CCNP Miguelangel Luna**

---

## CONTENIDOS (PROMPT POR CADA SEMANA):

| Case | Title | Description |
| :--- | :--- | :--- |
| **01** | [Week 1](./resources/masterpr.md/) | Master Prompt |


[Herramientas Terraform](https://spacelift.io/blog/terraform-tools)

## 1. Introduction and Theoretical Framework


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

## 3. INSTALAR OLLAMA:

**3.1) Instalar Ollama:**

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/ollama.sh)"
```
Opcional desinstalar ollama:

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/ollamaunistall.sh)"
```

## 4. DESCARGAR MODELO():

**4.1) Descargar, correr modelo y ver modelos instalados:**

**Instala el SLM.**

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/modelinstall.sh)"
```

## 5. CREAR ENTORNO VIRTUAL Y ACTIVARLO:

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
venv/
├── bin/
│   ├── activate          ← script que activa el entorno
│   ├── python            ← enlace al Python 3.14 del sistema
│   ├── pip               ← pip aislado del venv
│   ├── uvicorn           ← ejecutable de Uvicorn
│   └── fastapi           ← CLI de FastAPI (si aplica)
├── lib/
│   └── python3.14/
│       └── site-packages/  ← aquí viven FastAPI, Pydantic, etc.
├── include/
└── pyvenv.cfg            ← configuración del entorno
```


## 7. ESTRUCTURA INICIAL DEL PROYECTO:

```bash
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

## 8. DEFINIR MODELO DE DATOS schemas.py:

Crear un "molde" o "esquema" que define exactamente cómo deben verse los datos que un cliente (por ejemplo, un navegador o una app) envía a tu API. estás definiendo el contrato de entrada de tu API para que FastAPI haga la "magia" de validar, documentar y tipar los datos antes de que lleguen a tu lógica de negocio

¿Qué hace línea por línea?

**from pydantic import BaseModel:** Importa BaseModel, una clase base de la librería Pydantic (que se instaló automáticamente al instalar FastAPI). Pydantic se especializa en validar datos usando los type hints (anotaciones de tipo) de Python.

**class QuestionRequest(BaseModel):** Creas una clase llamada QuestionRequest que hereda de BaseModel. Esto le dice a Python: "Esto no es una clase normal, es un modelo de validación de datos".

**question: str:** Defines que este modelo debe tener un campo llamado question, y que su valor tiene que ser un texto (str).

```bash
from pydantic import BaseModel

class QuestionRequest(BaseModel):
    question: str
****
```

## 9. Crear ollama_client.py:

Este archivo **ollama_client.py** es el "puente" o cliente que conecta tu aplicación de FastAPI con el modelo de lenguaje (LLM) que se ejecuta localmente a través de Ollama.

En términos de arquitectura de software, estás separando las responsabilidades. En lugar de meter todo el código en tu archivo principal (por ejemplo, main.py), creas este módulo para que se encargue exclusivamente de hablar con la IA.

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

Este archivo demuestra una Arquitectura Limpia. Fíjate qué corto y legible es. No hay código para conectarse a internet, ni validaciones manuales, ni configuraciones complejas. ¿Por qué? Porque está orquestando piezas separadas:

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

✅ Ubuntu Server
✅ Python Virtual Environment
✅ Ollama
✅ Qwen2.5:7B
✅ FastAPI
✅ Uvicorn
✅ API escuchando en puerto 8000

---------------------------------------------------------------------------------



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
