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

Asigna 4 núcleos de CPU, 8–10GB de RAM, 20GB+ de disco.


**3.1)** Descargar la plantilla oficial de **Debian 12**:

En la Shell de Proxmox, actualiza el catálogo de plantillas y descarga la imagen mínima de **Debian 12 (bookworm)**:

```text
pveam update
pveam download local debian-12-standard_12.12-1_amd64.tar.zst
```


**3.2)** Crear el contenedor LXC optimizado para tus 12 GB de RAM:

Script crea LXC ID 202, 10 GB RAM, 2 GB Swap, 4 core CPU, 35 GB SSD (local-lvm) y red por DHCP. Además, **activa nesting=1.**

```text
pct create 202 local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst \
  --hostname ollama-lxc \
  --cores 4 \
  --memory 10240 \
  --swap 2048 \
  --storage local-lvm \
  --rootfs local-lvm:35 \
  --net0 name=eth0,bridge=vmbr0,ip=dhcp \
  --features nesting=1 \
  --unprivileged 1 \
  --onboot 1
```

We are going to create an "isolated space" to install pyATS without affecting the VM's base system.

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
