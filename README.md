# Chequear Conexion (IPv4 vs IPv6)

Herramienta de diagnóstico de red para **Windows**, **Linux** y **macOS** que compara conectividad IPv4 e IPv6 contra `speedtest.mia11.us.leaseweb.net` (puertos `5201`–`5210` con reintento automático si el servidor está ocupado).

## ¿Qué hace?

1. **Verifica el sistema operativo y requisitos** (`ping`, `iperf3`, etc.) antes de instalar y ejecutar.
2. **Detecta IP pública IPv4 e IPv6** de salida.
3. **Ejecuta pruebas de latencia** (`ping -4` y `ping -6`, 10 paquetes) extrayendo `Min / Avg / Max` y `%` de pérdida.
4. **Ejecuta pruebas de velocidad con `iperf3`** en modo JSON (`-J`) con 4 hilos (`-P 4`) para bajada (`-R`) y subida en IPv4 (`-4`) e IPv6 (`-6`), convirtiendo los resultados a **Mbps**.
5. **Muestra una tabla comparativa** IPv4 vs IPv6 y guarda el registro en `logs/`.
6. **Deja disponible el comando `chequearconexion`** desde cualquier terminal (y en Windows crea el acceso directo **Chequear Conexion** en el escritorio).

---

## Instalación rápida

### Windows (PowerShell / CMD)

**Sin necesidad de tener Git instalado (un solo comando en PowerShell):**

```powershell
$zip="$env:TEMP\cc.zip"; $dir="$env:TEMP\cc"; Invoke-WebRequest "https://github.com/llopezs21/chequear-conexion/archive/refs/heads/main.zip" -OutFile $zip; Expand-Archive $zip $dir -Force; powershell -NoProfile -ExecutionPolicy Bypass -File "$dir\chequear-conexion-main\install.ps1" -RunNow
```

**Con Git:**

```powershell
git clone https://github.com/llopezs21/chequear-conexion.git
cd chequear-conexion
.\install.cmd
```

> El instalador verifica Windows y PowerShell, instala `iperf3` automáticamente (vía `winget`, `choco` o `scoop` si falta), copia los scripts a `C:\Tools\ChequearConexion\` (o `%LOCALAPPDATA%\ChequearConexion` si no hay permisos), agrega la carpeta al `PATH` del usuario y crea el acceso directo en el Escritorio.

También puedes instalar y ejecutar inmediatamente:

```powershell
.\install.cmd -RunNow
```

### Linux / macOS

```bash
git clone https://github.com/llopezs21/chequear-conexion.git
cd chequear-conexion
chmod +x install.sh
./install.sh
```

> El instalador detecta la distribución de Linux o macOS, verifica e instala dependencias (`iperf3`, `curl`, `ping`, `python3`/`jq`), copia `chequearconexion` a `~/.local/bin/` y actualiza tu `PATH`.

---

## Uso

Una vez instalado, abre una nueva terminal y ejecuta:

```text
chequearconexion
```

En Windows también puedes usar el acceso directo **Chequear Conexion** en el escritorio (mantiene la ventana abierta al finalizar).

### Parámetros opcionales (Windows)

```powershell
chequearconexion -Server speedtest.mia11.us.leaseweb.net -PingCount 10 -Streams 4
```

## Logs

- **Windows:** `C:\Tools\ChequearConexion\logs\diagnostico_YYYYMMDD_HHmmss.log`
- **Linux / macOS:** `~/.local/share/chequearconexion/logs/diagnostico_YYYYMMDD_HHmmss.log`

> La carpeta `logs/` está incluida en `.gitignore` para evitar subir IPs públicas o resultados personales al repositorio.
