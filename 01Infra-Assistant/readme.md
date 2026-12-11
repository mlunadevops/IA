# TECHNICAL LOG & AUTOMATION ENGINEERING GUIDE

## Infraestructure Assistant
**CCNP Miguelangel Luna**

---

## CONTENIDOS (PROMPT POR CADA SEMANA):

| Case | Title | Description |
| :--- | :--- | :--- |
| **01** | [Week 1](./resources/masterpr.md/) | Master Prompt |
| **01** | [Week 1](./resources/phase1pr.md/) | Phase 1 |
| **02** | [Week 2](./resources/phase2pr.md) | Phase 2 |
| **03** | [Week 3](./resources/phase3pr.md) | Phase 3 |
| **04** | [Week 4](./resources/phase4pr.md) | Phase 4 |
| **05** | [Week 5](./resources/phase5pr.md) | Phase 5 |
| **06** | [Week 6](./resources/phase6pr.md) | Phase 6 |
| **07** | [Week 7](./resources/phase7pr.md) | Phase 7 |




[Herramientas Terraform](https://spacelift.io/blog/terraform-tools)

## 1. Introduction and Theoretical Framework

**pyATS =** The infrastructure for organizing, running, and reporting automated network tests in a professional way.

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

## 3. INSTALAR OLLAMA ():

**1.1) Instalar Ollama:**

```text
curl -fsSL https://ollama.com/install.sh | sh
```

**1.1) Verificar Instalacion:**

```text
ollama --version
```

## 4. DESCARGAR MODELO():

**4.1) Descargar, correr modelo y ver modelos instalados:**

```text
ollama pull qwen2.5:7b
ollama run qwen2.5:7b
```

![Consultar Modelo](images/01askIA.png)


## 5. CREAR DIRECTORIO DE PROYECTO:

**5.1) Descargar, correr modelo y ver modelos instalados:**

```bash
mkdir ai-infra-assistant
cd ai-infra-assistant
```

## 6. CREAR ENTORNO VIRTUAL Y ACTIVARLO:

Flujo de trabajo:

**1)** Crear el entorno:                            **python3 -m venv venv**.

**2)** Activar el entorno:                          **source venv/bin/activate**

**3)** Instalar Dependencias y librerias:           **pip install fastapi uvicorn requests**

**4)** Generar el archivo **requirements.txt**:      **pip freeze > requirements.txt**
 
**5)** Escribes tu código de Python (ej. main.py): .

Nota: Lo subes a GitHub junto con requirements.txt (pero sin la carpeta venv), Cualquier otra persona que clone tu repositorio solo tendrá que hacer pip install -r requirements.txt para tener su entorno listo y trabajar.


**6.1) Crea entorno vitual y activacion:**

```bash
apt install python3.14-venv
python3 -m venv venv
source venv/bin/activate
pip install fastapi uvicorn requests
pip freeze > requirements.txt
```

![Consultar Modelo](images/02askIA.png)


**6.2) Descarga de librerias (fastapi, unicorn,request):**

**fastapi:** Un framework web moderno y muy rápido para crear APIs con Python.

**uvicorn:** Un servidor web (ASGI) que se encarga de "levantar" y servir tu aplicación FastAPI.

**requests:** Una librería muy popular para hacer peticiones HTTP (es decir, para que tu código actúe como un navegador y consuma otras APIs o páginas web).

Para qué sirve: Como el entorno virtual está activo, estas librerías se instalarán dentro de la carpeta venv, quedando aisladas del resto del sistema

```bash
pip install fastapi uvicorn requests
```

**6.3) Guardar librerias y dependencias en archivo (requirements.txt):**

```bash
pip freeze > requirements.txt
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

## 8. Crear schemas.py:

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
