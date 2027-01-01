# TECHNICAL LOG & AUTOMATION ENGINEERING GUIDE

## Sentinel-NX + Capa de Orquestación Python
**CCNP Miguelangel Luna**

---

## CONTENIDOS:

| Case | Title | Description |
| :--- | :--- | :--- |
| **01** | [Claude & n8n AI Agents](./case-01-Google-Auth/) | Agentes Claude . |

**Model Card (Sentinel-NX — Cisco IOS-XE Config Assistant (V3.1, GGUF)):** [Hugging Face](https://huggingface.co/tnadmin/Sentinel-NX)

**Github Repo:** [Github Sentinel-NX](https://github.com/tnadmin1/Sentinel-NX)

**Matiz clave:** un modelo pequeño bien entrenado y con buenos datos puede superar a uno grande mal entrenado.

## 1. Introduction and Theoretical Framework

Syslog Server as **Troubleshooting Tool:**

Desplegar el modelo **Sentinel-NX (Qwen2.5-Coder-3B fine-tuned para Cisco IOS-XE)** con un system prompt estricto, y construir una capa de orquestación en Python que filtre artefactos y descomponga tareas por dispositivo antes de enviar configuración al servidor MCP de GNS3.

**Parámetro de un modelo:** Valor numérico ajustable que el modelo aprende en el entrenamiento y que queda fijo al usarlo (inferencia).

**Peso:**  Número que guarda el conocimiento del modelo y que determinan cómo se comporta el modelo. Se llaman "pesos" porque ponderan la importancia de cada conexión entre neuronas.**"Más peso"** = **más parámetros** = **más capacidad**, pero también más recursos y costo.

**Un sesgo (bias, en inglés):** Número fijo que se suma al resultado de una neurona artificial para ajustar su punto de partida, permitiendo que el modelo tome mejores decisiones aunque las entradas sean cero o muy bajas.

La fórmula básica de una neurona:

Para entender cómo trabaja junto al peso, mira esta operación simple:

**Resultado = (Entrada × Peso) + Sesgo.**

• El Peso **multiplica la entrada (decide qué tan importante es un dato)**.

• El Sesgo se suma al final **(desplaza o "empuja" el resultado hacia arriba o hacia abajo)**.

Un ejemplo cotidiano:

Imagina que una neurona decide si debes salir con paraguas (Resultado > 10):

• **Entrada**: Porcentaje de nubes (0 si está totalmente despejado).

• **Peso:** Importancia de las nubes (0.2).

• **Sesgo:** Tu nivel de precaución base (+3).

Si el cielo está despejado (Entrada = 0), sin sesgo el cálculo sería 0 × 0.2 = 0. Gracias al sesgo (+3), la neurona no parte desde cero absoluto, sino desde una base mínima que le da flexibilidad para ajustarse a patrones más complejos.

 **Cuantización:** redondear esos números **(pesos)** para que ocupen menos espacio en **memoria RAM**, sacrificando un poquito de **precisión decimal**.

Ejemplo de  **cuantización:** 

•  **Sin cuantizar (FP16):** Cada peso se guarda con muchos decimales (ej. 0.84739201). Es muy preciso, pero pesa mucho en RAM.

•  **Cuantizado (ej. Q4 o Q8):** Se redondea a un número más corto y sencillo (ej. 0.85). El archivo se  **vuelve mucho más ligero y rápido de leer para tu CPU o tarjeta gráfica, casi sin que notes pérdida de inteligencia en las respuestas.**

Como saber si un modelo esta Cuantizado, puedes calcularlo multiplicando el número de parámetros (en miles de millones) por los bytes que ocupa cada parámetro:

• **Sin cuantizar (FP16 / 16 bits):** Pesa aproximadamente el doble de sus parámetros. (Ejemplo: un modelo de 8B pesa ~16 GB).

• **Cuantizado a 8 bits (Q8):** Pesa aproximadamente lo mismo que sus parámetros. (Ejemplo: un 8B pesa ~8.5 GB).

• **Cuantizado a 4 bits (Q4)** Pesa aproximadamente la mitad de sus parámetros. (Ejemplo: un 8B pesa ~4.5 - 5 GB).

Se puede Cuantizar un modelo directamente desde ollama, ejemplo:

```text
ollama create mi-modelo-q4 -f Modelfile --quantize q4_K_M
```

**GGUF (GPT-Generated Unified Format:**. Formato de archivo binario **(.gguf)** diseñado para guardar y ejecutar modelos de IA (LLMs) de forma local en PC, sin necesidad de GPU. En lugar de tener muchos archivos sueltos (configuración, diccionario de palabras, pesos por partes), GGUF lo empaqueta todo en un solo archivo listo para usar por programas como **Ollama, LM Studio o llama.cpp.**


 Para crear archivos **.gguf (el estándar):**

• **llama.cpp (llama-quantize):** Es la herramienta de referencia. Primero convierte el modelo original de Hugging Face (.safetensors en FP16/BF16) a un .gguf sin comprimir usando el script convert_hf_to_gguf.py, y luego lo comprime al nivel deseado (por ejemplo, Q4_K_M o Q8_0) con el binario llama-quantize. También permite usar una matriz de importancia (imatrix) para conservar mejor la precisión en cuantizaciones bajas.

• **Unsloth:** Ideal si acabas de hacer fine-tuning o quieres exportar directamente desde Python. Permite guardar el modelo entrenado directamente en formatos GGUF (incluyendo cuantizaciones dinámicas propias como UD-Q4_K_XL) con una sola línea de código.

• **Hugging Face Spaces (GGUF-my-repo):** Si no quieres compilar ni gastar RAM local en la conversión, existen espacios web oficiales en Hugging Face donde pegas el enlace del modelo original, eliges la cuantización y el servidor genera el archivo .gguf por ti.

**Nota:** Por ejemplo un LLM de 7B luego de cuantizar pesaria pesaria como 3.5Gb y vendria en un archivo  GGUF.


## 2. Topology

![Arquitectura](images/01Topologia.jpg)

```text
1. Cliente LLM
   └─▶ tool call: configure_iosxe(prompt="...")
          │
          ▼
2. MCP Server
   └─▶ Orchestrator.run(prompt)          ← llamada síncrona (o async)
          │
          ▼
3. Orchestrator
   ├─▶ OllamaBackend.chat(prompt)        ← HTTP :11434
   │      └─▶ Ollama + sentinel-strict
   │             └─▶ devuelve texto crudo
   ├─▶ strip_thought(texto)
   ├─▶ Validators (wildcard, placeholder)
   ├─▶ si falla → re-prompt → vuelve a Ollama (bucle interno)
   └─▶ devuelve config validada al MCP   ← return de la función
          │
          ▼
4. MCP Server
   └─▶ aplica la config validada a la red real
          ├─ GNS3 API / telnet
          ├─ Packet Tracer
          └─ SSH al CSR1000v (netmiko/paramiko)
          │
          ▼
5. MCP Server
   └─▶ devuelve resultado al Cliente LLM
          ("ACL 10 configurada en R1")
```

Arquitectura de referencia:

```text
[Usuario]
    ↓
[orchestrator.py]
    ├── strip_thought()                    ← filtra <thought>...</thought>
    ├── construir prompt por dispositivo   ← Opción A: una llamada por router
    ├── llamar a Ollama (sentinel-strict)
    ├── strip_thought(respuesta)
    ├── validación determinista            ← verificar que solo contenga lo solicitado
    └── enviar config al MCP Server de GNS3
```

Principio de diseño: **no confiar en que el modelo 3B "se discipline" por sí solo**. La confiabilidad se construye con cuatro capas superpuestas:

**Capa 1:** System prompt estricto **(sentinel-strict)** → reduce explicaciones y comandos no solicitados

**Capa 2:** Filtro **strip_thought** → elimina artefactos de razonamiento

**Capa 3:** Descomposición por dispositivo, primero R1 luego R2, uno por uno → reduce carga cognitiva del modelo 3B

**Capa 4**: Validación determinista → rechaza valores inventados y comandos fuera de alcance.

## 3. IMPLEMENTATION:

**3.1) Instalar LXC:** Instala el contenedor en Proxmox.

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/01lxcreation.sh)"
```
## 3.2 INSTALACION DE MOTOR OLLAMA Y PUBLICACION EN RED:

**3.2) Instalar OLLAMA:** Script **(ollama.sh)** instala OLLAMA y expone **API HTTP** en **11434, para acceder modelos en red** 

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/01Infra-Assistant/scripts/ollama.sh)"
```
![Install Ollama](images/Installollama0.png)

**Nota:** Ollama se encarga de exponer todos los modelos disponibles a traves de su URL API, ejemplo **(http://192.168.0.126:11434).**

## 3.3 DESCARGA Y CORRE EL MODELO (NO HACE FALTA):

**3.3)** Descarga y corre (**[hf.co/tnadmin/Sentinel-NX:Q8_0](https://github.com/tnadmin1/Sentinel-NX)**) en Ollama : y abre una sesión interactiva. Salir con **/bye**

```text
ollama run hf.co/tnadmin/Sentinel-NX:Q8_0
```

![Install Ollama](images/Installollama.png)

https://huggingface.co/tnadmin/Sentinel-NX

## 3.3 DESCARGA DEL MODELO FUENTE (**[hf.co/tnadmin/Sentinel-NX:Q8_0](https://github.com/tnadmin1/Sentinel-NX)**) Y CREACION DE MODELO PERSONALIZADO (sentinel-nx-cfg:latest) A TRAVES DE LA TECNICA (Model derivation / model packaging):

**3.3) Crear modelo derivado usando el archivo Modelfile:** Define y empaqueta el modelo fuente (**[hf.co/tnadmin/Sentinel-NX:Q8_0](https://github.com/tnadmin1/Sentinel-NX)**) para que tenga una configuración propia, ejemplo, **system prompt estricto** y **temperatura 0**, parámetros de inferencia optimizados con validación de cada paso, que estan definidos en el archivo Modelfile, convirtiendolo en un asistente de **configuración Cisco IOS-XE estricto**. En pocas palabras, crea un modelo personalizado usando la tecnica **(Model derivation / model packaging)** a partir del LLM original (**[hf.co/tnadmin/Sentinel-NX:Q8_0](https://github.com/tnadmin1/Sentinel-NX)**) generando el modelo empaquetado llamado de forma predeterminada **(sentinel-nx-cfg:latest)** por el script con los valores definidos en el Modelfile.

Pasos que hace el script:

1) Descargar el modelo (**[hf.co/tnadmin/Sentinel-NX:Q8_0](https://github.com/tnadmin1/Sentinel-NX)**).
2) Aplica los valores definidos en el Modelfile al LLM descargado en paso 1 (**[hf.co/tnadmin/Sentinel-NX:Q8_0](https://github.com/tnadmin1/Sentinel-NX)**).
3) Obtiene un LLM wrapped llamado por default **(sentinel-nx-cfg:latest)**

El siguiente script crea el modelo empaquetado llamado de forma predeterminada **(sentinel-nx-cfg:latest)**, basicamente a traves del comando **ollama create sentinel-nx-cfg:latest -f Modelfile**, que se ejecuta dentro del script.

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/LLM-IOS-XE/scripts/modelfile.sh)"
```

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/LLM-IOS-XE/scripts/modelfile1.sh)"
```

El comando **ollama list** muestra el modelo original (**[hf.co/tnadmin/Sentinel-NX:Q8_0](https://github.com/tnadmin1/Sentinel-NX)**) y el modelo wrapped **(sentinel-nx-cfg:latest)** usando el modelfile.

![Imagen Modelo Original y empaquetado](images/Modelgrapped.png)

**Nota:** El archivo Modelfile, personaliza el (**[Sentinel-NX:Q8_0](https://github.com/tnadmin1/Sentinel-NX)**)

![Imagen Modelo Original y empaquetado](images/Installollama.png)

**3.4) Correr el modelo personalizado (sentinel-strict):**

```text
ollama run sentinel-strict
```

**3.5) Verificar el modelo personalizado:**

```text
ollama show sentinel-strict --modelfile
```

En la salida debe aparecer la línea SYSTEM **"You are a Cisco IOS-XE..."**. Si no aparece, el ollama create no aplicó el SYSTEM correctamente.

## 4. BENCHMARK DEL MODELO:

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/LLM-IOS-XE/scripts/benchmark1.sh)"
```

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/LLM-IOS-XE/scripts/benchmark1.sh)"
```

## 5. Capa de orquestación en Python:

El orquestador es la capa de control de calidad entre el **MCP y Ollama**. Recibe un prompt, llama al modelo, limpia la salida, la valida y, si falla, reintenta corregirla. Explicacion del orquestador, pipeline (en cada intento):

1. Llama a Ollama con el prompt.

2. Limpia la salida (strip_thought, strip_code_fences).

3. Valida con los plugins (WildcardValidator, PlaceholderValidator, OspfRouterIdValidator).

4. Si pasa → devuelve la config validada al MCP.

5. Si falla → re-prompt al modelo con el error y vuelve al paso 1 (hasta max_retries).

**Conclusion:** prompt → Ollama → limpiar → validar → (reintentar si falla) → config válida. El orquestador no sabe de MCP ni de Cisco; solo garantiza que lo que devuelve es limpio y válido.

Ese **orchestrator.py** es el primer paso de un pipeline, en este caso lo vamos a adaptar de la siguiente manera:

```text
Prompt → Ollama (sentinel-strict) → strip_thought() → validación IOS-XE → GNS3/CSR1000v
```

**4.1)** Ejecutar el archivo **orchestrator.py** (python):

```text
curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/LLM-IOS-XE/scripts/orchestrator.py | python3 - "Create a standard ACL 10 that permits 192.168.0.0/24."
```

## 6. MCP:

El MCP debe entender lo siguiente Descomponer tareas por dispositivo:**

MCP: es quien debe descomponer "configura R1 y R2" en dos llamadas (prompt_r1, prompt_r2), una por dispositivo, y llamar al orquestador dos veces.

Por qué:

sentinel-nx-cfg es un modelo de 3B con contexto corto y fine-tune estricto; pedirle dos dispositivos a la vez aumenta el riesgo de mezclar interfaces, IPs o router-ids.

Una llamada por dispositivo = una validación por dispositivo = un error localizado y corregible por el re-prompt.

El orquestador no debe saber de "dispositivos"; esa lógica pertenece al MCP (que sí conoce la topología).

Regla práctica:

1 dispositivo = 1 prompt = 1 llamada al orquestador = 1 config validada.

El MCP itera sobre los dispositivos y agrega los resultados.



En lugar de pedir "configura R1 y R2" en una sola llamada, divide la tarea en una llamada por dispositivo:

```text
def build_device_prompt(device_name, interface, ip, mask, router_id, area="0"):
    return f"""Configura OSPF área {area} en {device_name}.
Interfaz: {interface}
IP: {ip} {mask}
Process ID: 1
Router ID: {router_id}
Solo genera la configuración de {device_name}, no incluyas otro dispositivo."""

# Llamada 1: R1
prompt_r1 = build_device_prompt("R1", "GigabitEthernet1/0", "10.0.0.1", "255.255.255.252", "1.1.1.1")
config_r1 = strip_thought(call_sentinel(prompt_r1))

# Llamada 2: R2
prompt_r2 = build_device_prompt("R2", "GigabitEthernet1/0", "10.0.0.2", "255.255.255.252", "2.2.2.2")
config_r2 = strip_thought(call_sentinel(prompt_r2))
```

## 7. RAG + MCP:

AnythingLLM puede simplificar la infraestructura de **"RAG + MCP"**:

AnythingLLM puede simplificar la infraestructura de "RAG + MCP":

Componente	                     Función

**Modo Query:**              Fuerza al modelo a responder solo con contenido de documentos cargados (plantillas IOS-XE verificadas)

**MCP nativo**	             Carga el servidor MCP de GNS3 vía **anythingllm_mcp_servers.json**

**RAG configurable:**	     Estrategia **"Accuracy Optimized"**, contexto 4-6 fragmentos, reranking

**Ollama integration:**	     Apunta a **http://127.0.0.1:11434**, modelo **sentinel-strict**

**Limitación:**              AnythingLLM no reemplaza la validación determinista. No intercepta valores inventados ni comandos fuera de alcance. La combinación práctica es: AnythingLLM se encarga de orquestación y recuperación; tu script Python se encarga de la validación posterior (verificar formato de comandos, detectar valores inventados, verificar que no se excedió el alcance solicitado).




```text
iex (irm "https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/LLM-IOS-XE/scripts/scr.ps1")
```
