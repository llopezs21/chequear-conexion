[CmdletBinding()]
param(
    [string]$InstallDir = "C:\Tools\ChequearConexion",
    [switch]$NoShortcut,
    [switch]$RunNow
)

$ErrorActionPreference = "Stop"

try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
} catch {}

Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "  INSTALADOR DE CHEQUEAR CONEXION (Windows)" -ForegroundColor Cyan
Write-Host "=========================================================================" -ForegroundColor Cyan

# 1. Verificar Sistema Operativo
Write-Host ""
Write-Host "[1/5] Verificando sistema operativo..." -ForegroundColor Yellow

$isWindowsHost = ($env:OS -eq "Windows_NT") -or ($PSVersionTable.Platform -eq "Win32NT") -or (-not $PSVersionTable.Platform)
if (-not $isWindowsHost) {
    Write-Host "ERROR: Sistema operativo no compatible con install.ps1." -ForegroundColor Red
    Write-Host "En Linux o macOS ejecuta: chmod +x install.sh && ./install.sh" -ForegroundColor Yellow
    exit 1
}

try {
    $osInfo = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
    $osCaption = $osInfo.Caption.Trim()
    $osBuild = $osInfo.BuildNumber
} catch {
    $osCaption = [System.Environment]::OSVersion.VersionString
    $osBuild = [System.Environment]::OSVersion.Version.Build
}
$arch = if ([Environment]::Is64BitOperatingSystem) { "64-bit" } else { "32-bit" }
$psVer = $PSVersionTable.PSVersion

Write-Host "  Sistema Operativo : $osCaption (Build $osBuild, $arch)" -ForegroundColor Green
Write-Host "  PowerShell        : $psVer" -ForegroundColor Green

if ($psVer.Major -lt 5) {
    Write-Host "ERROR: Se requiere PowerShell 5.1 o superior." -ForegroundColor Red
    exit 1
}

# 2. Verificar requisitos (ping, iperf3)
Write-Host ""
Write-Host "[2/5] Verificando requisitos de instalacion..." -ForegroundColor Yellow

$pingCmd = Get-Command ping.exe -ErrorAction SilentlyContinue
if (-not $pingCmd) {
    Write-Host "ERROR: 'ping.exe' no esta disponible en este equipo." -ForegroundColor Red
    exit 1
}
Write-Host "  [OK] ping encontrado en: $($pingCmd.Source)" -ForegroundColor Green

function Find-Iperf3Binary {
    $cmd = Get-Command iperf3 -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }

    $wingetPkgRoot = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages"
    if (Test-Path $wingetPkgRoot) {
        $found = Get-ChildItem -Path $wingetPkgRoot -Filter "iperf3.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    return $null
}

$iperfPath = Find-Iperf3Binary
if ($iperfPath) {
    Write-Host "  [OK] iperf3 encontrado en: $iperfPath" -ForegroundColor Green
} else {
    Write-Host "  [!] iperf3 no esta instalado. Intentando instalar automaticamente..." -ForegroundColor DarkYellow
    $installed = $false

    if (Get-Command winget -ErrorAction SilentlyContinue) {
        Write-Host "  -> Instalando iperf3 mediante winget (ar51an.iPerf3)..." -ForegroundColor Cyan
        & winget install -e --id ar51an.iPerf3 --accept-package-agreements --accept-source-agreements
        if ($LASTEXITCODE -eq 0) { $installed = $true }
    } elseif (Get-Command choco -ErrorAction SilentlyContinue) {
        Write-Host "  -> Instalando iperf3 mediante Chocolatey..." -ForegroundColor Cyan
        & choco install iperf3 -y
        if ($LASTEXITCODE -eq 0) { $installed = $true }
    } elseif (Get-Command scoop -ErrorAction SilentlyContinue) {
        Write-Host "  -> Instalando iperf3 mediante Scoop..." -ForegroundColor Cyan
        & scoop install iperf3
        if ($LASTEXITCODE -eq 0) { $installed = $true }
    }

    # Refrescar PATH de la sesion actual
    $env:Path = [Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [Environment]::GetEnvironmentVariable("Path", "User")
    $iperfPath = Find-Iperf3Binary

    if (-not $installed -and -not $iperfPath) {
        Write-Host "ERROR: No se pudo instalar iperf3 automaticamente." -ForegroundColor Red
        Write-Host "Instala iperf3 manualmente con: winget install -e --id ar51an.iPerf3" -ForegroundColor Yellow
        Write-Host "O descargalo desde https://iperf.fr/iperf-download.php y vuelve a ejecutar este instalador." -ForegroundColor Yellow
        exit 1
    }

    Write-Host "  [OK] iperf3 instalado correctamente: $iperfPath" -ForegroundColor Green
}

# 3. Copiar archivos a la carpeta de instalacion
Write-Host ""
Write-Host "[3/5] Instalando archivos de chequearconexion..." -ForegroundColor Yellow

$SourceDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$SrcPs1 = Join-Path $SourceDir "chequearconexion-core.ps1"
$SrcCmd = Join-Path $SourceDir "chequearconexion.cmd"

if (-not (Test-Path $SrcPs1) -or -not (Test-Path $SrcCmd)) {
    Write-Host "ERROR: No se encontraron 'chequearconexion-core.ps1' y 'chequearconexion.cmd' junto al instalador." -ForegroundColor Red
    exit 1
}

try {
    if (-not (Test-Path $InstallDir)) {
        New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    }
    $probeFile = Join-Path $InstallDir ".write_test"
    "ok" | Set-Content -Path $probeFile -ErrorAction Stop
    Remove-Item -Path $probeFile -Force -ErrorAction SilentlyContinue
} catch {
    $fallbackDir = Join-Path $env:LOCALAPPDATA "ChequearConexion"
    Write-Host "  [!] Sin permisos en '$InstallDir'. Usando carpeta de usuario: $fallbackDir" -ForegroundColor DarkYellow
    $InstallDir = $fallbackDir
    if (-not (Test-Path $InstallDir)) {
        New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    }
}

$LogsDir = Join-Path $InstallDir "logs"
if (-not (Test-Path $LogsDir)) {
    New-Item -ItemType Directory -Path $LogsDir -Force | Out-Null
}

# Eliminar chequearconexion.ps1 antiguo si existe para evitar que PowerShell lo priorice sobre .cmd
$legacyPs1 = Join-Path $InstallDir "chequearconexion.ps1"
if (Test-Path $legacyPs1) {
    Remove-Item -Path $legacyPs1 -Force -ErrorAction SilentlyContinue
}

Copy-Item -Path $SrcPs1 -Destination (Join-Path $InstallDir "chequearconexion-core.ps1") -Force
Copy-Item -Path $SrcCmd -Destination (Join-Path $InstallDir "chequearconexion.cmd") -Force

Write-Host "  [OK] Archivos copiados en: $InstallDir" -ForegroundColor Green

# 4. Agregar al PATH del usuario
Write-Host ""
Write-Host "[4/5] Configurando comando 'chequearconexion' en el PATH del usuario..." -ForegroundColor Yellow

$toolDirNormalized = $InstallDir.TrimEnd('\') + '\'
$currentUserPath = [Environment]::GetEnvironmentVariable("Path", "User")
$entries = @()
if ($currentUserPath) {
    $entries = $currentUserPath -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
}

$alreadyPresent = $entries | Where-Object { $_.TrimEnd('\') -ieq $InstallDir.TrimEnd('\') }
if (-not $alreadyPresent) {
    $newUserPath = ($entries + $toolDirNormalized) -join ';'
    [Environment]::SetEnvironmentVariable("Path", $newUserPath, "User")
    Write-Host "  [OK] Agregado '$toolDirNormalized' al PATH del usuario." -ForegroundColor Green
} else {
    Write-Host "  [OK] '$toolDirNormalized' ya estaba en el PATH del usuario." -ForegroundColor Green
}

# Actualizar PATH de la sesion actual tambien
if (($env:Path -split ';') -notcontains $InstallDir -and ($env:Path -split ';') -notcontains $toolDirNormalized) {
    $env:Path = "$env:Path;$toolDirNormalized"
}

# 5. Crear acceso directo en el Escritorio
Write-Host ""
Write-Host "[5/5] Creando acceso directo en el Escritorio..." -ForegroundColor Yellow

if ($NoShortcut) {
    Write-Host "  [--] Omitido por parametro -NoShortcut." -ForegroundColor DarkGray
} else {
    try {
        $desktop = [Environment]::GetFolderPath("Desktop")
        $shortcutPath = Join-Path $desktop "Chequear Conexion.lnk"
        $cmdTarget = Join-Path $InstallDir "chequearconexion.cmd"
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($shortcutPath)
        $shortcut.TargetPath = "$env:SystemRoot\System32\cmd.exe"
        $shortcut.Arguments = "/k `"$cmdTarget`""
        $shortcut.WorkingDirectory = $InstallDir
        $shortcut.Description = "Diagnostico de conexion IPv4 vs IPv6 (ping + iperf3)"
        $shortcut.IconLocation = "$env:SystemRoot\System32\shell32.dll,14"
        $shortcut.Save()
        Write-Host "  [OK] Acceso directo creado: $shortcutPath" -ForegroundColor Green
    } catch {
        Write-Host "  [!] No se pudo crear el acceso directo en el Escritorio: $($_.Exception.Message)" -ForegroundColor DarkYellow
    }
}

Write-Host ""
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "  INSTALACION COMPLETADA" -ForegroundColor Green
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "Abre una nueva terminal (CMD o PowerShell) y ejecuta:" -ForegroundColor White
Write-Host "    chequearconexion" -ForegroundColor Yellow
Write-Host "O usa el acceso directo 'Chequear Conexion' en el Escritorio." -ForegroundColor White
Write-Host ""

if ($RunNow) {
    & (Join-Path $InstallDir "chequearconexion.cmd")
}
