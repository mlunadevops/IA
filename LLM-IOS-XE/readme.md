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

Desplegar el modelo Sentinel-NX (Qwen2.5-Coder-3B fine-tuned para Cisco IOS-XE) con un system prompt estricto, y construir una capa de orquestación en Python que filtre artefactos y descomponga tareas por dispositivo antes de enviar configuración al servidor MCP de GNS3.

**pyATS =** The infrastructure for organizing, running, and reporting automated network tests in a professional way.

## 2. Topology and BGP Neighbor Establishment

![BGP WEIGTH](images/01Topologia.jpg)

## 3. IMPLEMENTATION:

**Parts 1 and 2:** Create a Python virtual environment (venv).
We are going to create an "isolated space" to install pyATS without affecting the VM's base system.

**1.1) Create the working folder and enter it::**

```text
python3 -m venv csr1kv
```

**1.2) Enter the virtual environment:**

```text
cd csr1kv
```

**Part 3:** Use the pyATS Testing Library

**3.1) Install pyATS**

Inside the virtual environment (make sure you see (csr1kv) in your terminal), run:

```text
pip3 install pyats[full]
```


**3.2) Verify the installation**

Verify that it was installed correctly by running:

```text
pyats --help
```
