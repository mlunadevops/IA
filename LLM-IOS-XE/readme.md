# TECHNICAL LOG & AUTOMATION ENGINEERING GUIDE

## Sentinel-NX + Capa de Orquestación Python
**CCNP Miguelangel Luna**

---

## CONTENIDOS:

| Case | Title | Description |
| :--- | :--- | :--- |
| **01** | [Claude & n8n AI Agents](./case-01-Google-Auth/) | Agentes Claude . |

[Herramientas Terraform](https://spacelift.io/blog/terraform-tools)

## 1. Introduction and Theoretical Framework

Desplegar el modelo **Sentinel-NX (Qwen2.5-Coder-3B fine-tuned para Cisco IOS-XE)** con un system prompt estricto, y construir una capa de orquestación en Python que filtre artefactos y descomponga tareas por dispositivo antes de enviar configuración al servidor MCP de GNS3.


## 2. Topology and BGP Neighbor Establishment

![BGP WEIGTH](images/01Topologia.jpg)

## 3. IMPLEMENTATION:

**3.1):** Preparación del modelo en Ollama.

Esto descarga la **cuantización Q8_0 (~3.1 GB)** y abre una sesión interactiva. Puedes salir con **/bye**

```text
ollama run hf.co/tnadmin/Sentinel-NX:Q8_0
```

**3.2) Crear archivo Modelfile:**

```text
cat > Modelfile << 'EOF'
FROM hf.co/tnadmin/Sentinel-NX:Q8_0
SYSTEM "You are a Cisco IOS-XE configuration assistant. Output only strict, valid configuration for exactly what is requested. Do not invent values. Do not add descriptions, no shutdown, spanning-tree, or anything not explicitly requested."
PARAMETER temperature 0
EOF
```

**3.3) Crear el modelo personalizado:**

Esto crea un modelo llamado **sentinel-strict** que hereda los pesos de **Sentinel-NX** pero con el **system prompt estricto y temperatura 0.**

```text
ollama create sentinel-strict -f Modelfile
```

**3.4) Crear el modelo personalizado:**

```text
ollama run sentinel-strict
```

**3.5) Crear el modelo personalizado:**

```text
ollama show sentinel-strict --modelfile
```

En la salida debe aparecer la línea SYSTEM **"You are a Cisco IOS-XE..."**. Si no aparece, el ollama create no aplicó el SYSTEM correctamente.

## 4. Capa de orquestación en Python:

**4.1)** Crear el archivo **orchestrator.py**

```text
cat > orchestrator.py << 'EOF'
import re

def strip_thought(text: str) -> str:
    text = re.sub(r'<thought>.*?</thought>', '', text, flags=re.DOTALL)
    text = re.sub(r'<thought>.*', '', text, flags=re.DOTALL)
    return text.strip()

# ... aquí va el resto: llamada a Ollama, llamada al MCP de GNS3, etc.
EOF
```

**4.2)** Aplicar el filtro **strip_thought:**

El modelo Sentinel-NX emite un bloque **<thought>...</thought>** antes de la configuración. Este bloque es un artefacto fijo de entrenamiento (siempre dice lo mismo sobre "enrutamiento interno entre dos routers"), no razonamiento real, y no debe llegar a la capa de ejecución de GNS3, por lo cual sera filtrado.

```text

```
Dónde aplicarlo: justo después de recibir la respuesta de Ollama y antes de parsear la configuración o enviarla al MCP de GNS3.
