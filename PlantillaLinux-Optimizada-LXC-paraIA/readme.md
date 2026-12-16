# TECHNICAL LOG & AUTOMATION ENGINEERING GUIDE

## CREAR PLANTILLA OPTIMIZADA PARA CORRER OLLAMA EN LXC LINUX
**CCNP Miguelangel Luna**

---

## CONTENIDOS:

| Case | Title | Description |
| :--- | :--- | :--- |
| **01** | [Claude & n8n AI Agents](./case-01-Google-Auth/) | Agentes Claude . |

[Herramientas Terraform](https://spacelift.io/blog/terraform-tools)

## 1. Introduction and Theoretical Framework

Instalacion automatizada de OS optimizado para correr OLLAMA. En un PC Core I5 6ta Gen SSD y 12 Gb Ram.

## 2. Topology and BGP Neighbor Establishment

![BGP WEIGTH](images/01Topologia.jpg)

## 3. IMPLEMENTACION:

**3.1)** En Proxmox, crea un contenedor LXC, eligiendo la plantilla Debian 12 o Ubuntu 24.04.

```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/PlantillaLinux-Optimizada-LXC-paraIA/scripts/1lxccreator.sh)"
```



```text
bash -c "$(curl -fsSL https://raw.githubusercontent.com/mlunadevops/IA/refs/heads/main/PlantillaLinux-Optimizada-LXC-paraIA/scripts/1lxccreator1.sh)"
```

**1.1)** Instalar OLLAMA:

```text
bash -c "$(curl -fsSL https://github.com/mlunadevops/Relaciones/blob/main/PlantillaLinux-Optimizada-LXC-paraIA/scripts/ollamainstall.sh)"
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
