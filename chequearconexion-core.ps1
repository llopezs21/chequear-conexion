[CmdletBinding()]
param(
    [string]$Server = "speedtest.mia11.us.leaseweb.net",
    [int[]]$Ports = (5201..5210),
    [int]$PingCount = 10,
    [int]$Streams = 4,
    [int]$MaxPasses = 2
)

$ErrorActionPreference = "Stop"

# Ensure UTF-8 output where supported and TLS 1.2 for HTTPS IP lookups in PS 5.1
try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
} catch {}
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Verify OS is Windows
$isWindowsHost = ($env:OS -eq "Windows_NT") -or ($PSVersionTable.Platform -eq "Win32NT") -or (-not $PSVersionTable.Platform)
if (-not $isWindowsHost) {
    Write-Host "ERROR: Este script (.ps1) esta disenado para Windows. En Linux/macOS utiliza './chequearconexion.sh'." -ForegroundColor Red
    exit 1
}

function Get-OsSummary {
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $arch = if ([Environment]::Is64BitOperatingSystem) { "64-bit" } else { "32-bit" }
        return "{0} (Build {1}, {2}) | PowerShell {3}" -f $os.Caption.Trim(), $os.BuildNumber, $arch, $PSVersionTable.PSVersion.ToString()
    } catch {
        return "{0} | PowerShell {1}" -f [System.Environment]::OSVersion.VersionString, $PSVersionTable.PSVersion.ToString()
    }
}

function Find-Iperf3 {
    $cmd = Get-Command iperf3 -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }

    # Fallback: buscar en paquetes de WinGet del usuario si recien se instalo
    $wingetPkgRoot = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages"
    if (Test-Path $wingetPkgRoot) {
        $found = Get-ChildItem -Path $wingetPkgRoot -Filter "iperf3.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    return $null
}

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$LogsDir = Join-Path $ScriptDir "logs"
if (-not (Test-Path $LogsDir)) {
    New-Item -ItemType Directory -Path $LogsDir -Force | Out-Null
}

$Timestamp = Get-Date
$TimestampStr = $Timestamp.ToString("yyyy-MM-dd HH:mm:ss")
$LogFileName = "diagnostico_{0}.log" -f $Timestamp.ToString("yyyyMMdd_HHmmss")
$LogPath = Join-Path $LogsDir $LogFileName

$LogLines = New-Object System.Collections.Generic.List[string]
function Write-Log {
    param(
        [string]$Message = "",
        [ConsoleColor]$Color = [ConsoleColor]::Gray,
        [switch]$NoConsole
    )
    $LogLines.Add($Message)
    if (-not $NoConsole) {
        Write-Host $Message -ForegroundColor $Color
    }
}

function Get-PublicIP {
    param(
        [ValidateSet("IPv4", "IPv6")]
        [string]$Family
    )
    $urls = if ($Family -eq "IPv4") {
        @("https://api4.ipify.org", "https://ipv4.icanhazip.com")
    } else {
        @("https://api6.ipify.org", "https://ipv6.icanhazip.com")
    }

    foreach ($url in $urls) {
        try {
            $resp = Invoke-RestMethod -Uri $url -TimeoutSec 5 -UseBasicParsing -ErrorAction Stop
            if ($resp) {
                $ip = ($resp.ToString()).Trim()
                if ($Family -eq "IPv4" -and $ip -match '^\d{1,3}(\.\d{1,3}){3}$') {
                    return $ip
                }
                if ($Family -eq "IPv6" -and $ip -match ':') {
                    return $ip
                }
            }
        } catch {
            # Try next endpoint
        }
    }
    return "No disponible"
}

function Invoke-PingTest {
    param(
        [ValidateSet(4, 6)]
        [int]$IpVersion,
        [string]$Target,
        [int]$Count
    )

    $result = [PSCustomObject]@{
        Success = $false
        MinMs   = "N/A"
        AvgMs   = "N/A"
        MaxMs   = "N/A"
        LossPct = "N/A"
        Summary = "Sin respuesta"
        Raw     = ""
    }

    try {
        $flag = "-$IpVersion"
        $output = & ping.exe $flag -n $Count $Target 2>&1
        $rawText = ($output | ForEach-Object { $_.ToString() }) -join "`n"
        $result.Raw = $rawText

        # Extract packet loss % (English: "(0% loss)", Spanish: "(0% perdidos)")
        if ($rawText -match '\((\d+)%\s*(?:loss|perdidos)') {
            $result.LossPct = "$($Matches[1])%"
        }

        # Extract Min/Max/Avg (English or Spanish, tolerant of OEM encoding)
        if ($rawText -match 'Minimum\s*=\s*(\d+)ms,\s*Maximum\s*=\s*(\d+)ms,\s*Average\s*=\s*(\d+)ms') {
            $result.MinMs = $Matches[1]
            $result.MaxMs = $Matches[2]
            $result.AvgMs = $Matches[3]
            $result.Success = $true
        } elseif ($rawText -match 'M[^\s=]{1,3}nimo\s*=\s*(\d+)ms,\s*M[^\s=]{1,3}ximo\s*=\s*(\d+)ms,\s*Media\s*=\s*(\d+)ms') {
            $result.MinMs = $Matches[1]
            $result.MaxMs = $Matches[2]
            $result.AvgMs = $Matches[3]
            $result.Success = $true
        } elseif ($rawText -match '=\s*(\d+)ms,\s*[^\r\n=]+=\s*(\d+)ms,\s*[^\r\n=]+=\s*(\d+)ms') {
            $result.MinMs = $Matches[1]
            $result.MaxMs = $Matches[2]
            $result.AvgMs = $Matches[3]
            $result.Success = $true
        }

        if ($result.Success) {
            $result.Summary = "$($result.MinMs) / $($result.AvgMs) / $($result.MaxMs) ms"
        } elseif ($result.LossPct -eq "100%") {
            $result.Summary = "100% perdida"
        } else {
            $result.Summary = "Error / No disponible"
        }
    } catch {
        $result.Raw = $_.Exception.Message
        $result.Summary = "Error"
    }

    return $result
}

function Invoke-Iperf3Test {
    param(
        [string]$IperfPath,
        [ValidateSet(4, 6)]
        [int]$IpVersion,
        [ValidateSet("Upload", "Download")]
        [string]$Direction,
        [string]$Target,
        [int[]]$PortList,
        [int]$ParallelStreams,
        [int]$Passes
    )

    $result = [PSCustomObject]@{
        Success   = $false
        Mbps      = $null
        Display   = "Error"
        PortUsed  = $null
        ErrorInfo = ""
    }

    $dirLabel = if ($Direction -eq "Download") { "Bajada" } else { "Subida" }
    $lastError = ""

    for ($pass = 1; $pass -le $Passes; $pass++) {
        foreach ($port in $PortList) {
            $argsList = @(
                "-$IpVersion",
                "-c", $Target,
                "-p", $port.ToString(),
                "-P", $ParallelStreams.ToString(),
                "--connect-timeout", "5000",
                "-J"
            )
            if ($Direction -eq "Download") {
                $argsList += "-R"
            }

            Write-Host ("  -> IPv{0} {1}: probando puerto {2} (intento {3}/{4})..." -f $IpVersion, $dirLabel, $port, $pass, $Passes) -ForegroundColor DarkGray

            try {
                $rawLines = & $IperfPath @argsList 2>&1
                $rawJson = ($rawLines | ForEach-Object { $_.ToString() }) -join "`n"

                if (-not [string]::IsNullOrWhiteSpace($rawJson)) {
                    $parsed = $null
                    try {
                        $parsed = $rawJson | ConvertFrom-Json -ErrorAction Stop
                    } catch {
                        $lastError = "Salida no JSON en puerto ${port}: $($rawJson.Substring(0, [Math]::Min(140, $rawJson.Length)))"
                        continue
                    }

                    if ($parsed.PSObject.Properties["error"] -and -not [string]::IsNullOrWhiteSpace($parsed.error)) {
                        $errMsg = $parsed.error.ToString()
                        $lastError = "Puerto ${port}: $errMsg"
                        if ($errMsg -match "busy|unable to connect|timed out|refused|reset|interrupt") {
                            Start-Sleep -Milliseconds 500
                            continue
                        }
                        if ($errMsg -match "No route|unreachable|Name or service not known|Temporary failure|getaddrinfo|Network is unreachable|10051|10065|11001|11004") {
                            $result.ErrorInfo = $errMsg
                            $result.Display = "No disponible"
                            return $result
                        }
                        continue
                    }

                    if ($parsed.end) {
                        $bps = $null
                        if ($Direction -eq "Download") {
                            if ($parsed.end.sum_received -and $null -ne $parsed.end.sum_received.bits_per_second) {
                                $bps = [double]$parsed.end.sum_received.bits_per_second
                            } elseif ($parsed.end.sum_sent -and $null -ne $parsed.end.sum_sent.bits_per_second) {
                                $bps = [double]$parsed.end.sum_sent.bits_per_second
                            }
                        } else {
                            if ($parsed.end.sum_sent -and $null -ne $parsed.end.sum_sent.bits_per_second) {
                                $bps = [double]$parsed.end.sum_sent.bits_per_second
                            } elseif ($parsed.end.sum_received -and $null -ne $parsed.end.sum_received.bits_per_second) {
                                $bps = [double]$parsed.end.sum_received.bits_per_second
                            }
                        }

                        if ($null -ne $bps) {
                            $mbps = [math]::Round($bps / 1000000.0, 2)
                            $result.Success = $true
                            $result.Mbps = $mbps
                            $result.Display = ("{0:N2} Mbps (p:{1})" -f $mbps, $port)
                            $result.PortUsed = $port
                            return $result
                        }
                    }
                }
            } catch {
                $lastError = "Puerto ${port}: $($_.Exception.Message)"
            }
        }
        if ($pass -lt $Passes) {
            Start-Sleep -Seconds 2
        }
    }

    $result.ErrorInfo = $lastError
    $result.Display = "Fallido"
    return $result
}

# ==============================================================================
# Inicio del diagnostico
# ==============================================================================
$OsSummary = Get-OsSummary

Write-Log "=========================================================================" Cyan
Write-Log "  DIAGNOSTICO DE CONEXION IPv4 vs IPv6" Cyan
Write-Log "=========================================================================" Cyan
Write-Log "Sistema      : $OsSummary" Gray
Write-Log "Fecha y hora : $TimestampStr" Gray
Write-Log "Servidor     : $Server (puertos $($Ports[0])-$($Ports[-1]))" Gray
Write-Log "Hilos iperf3 : $Streams" Gray
Write-Log ""

# 1. Verificar requisitos e IPs publicas
Write-Log "[1/4] Verificando requisitos (ping, iperf3) y detectando IPs publicas..." Yellow

$pingCmd = Get-Command ping.exe -ErrorAction SilentlyContinue
if (-not $pingCmd) {
    Write-Log "ERROR: 'ping.exe' no se encuentra disponible en el sistema." Red
    $LogLines | Set-Content -Path $LogPath -Encoding UTF8
    exit 1
}

$IperfPath = Find-Iperf3
if (-not $IperfPath) {
    Write-Log "ERROR: 'iperf3' no esta instalado o no se encuentra en el PATH." Red
    Write-Log "Ejecuta 'install.cmd' o instala manualmente con: winget install -e --id ar51an.iPerf3" Yellow
    $LogLines | Set-Content -Path $LogPath -Encoding UTF8
    exit 1
}
Write-Log "  ping encontrado   : $($pingCmd.Source)" Green
Write-Log "  iperf3 encontrado : $IperfPath" Green

$PublicIPv4 = Get-PublicIP -Family "IPv4"
$PublicIPv6 = Get-PublicIP -Family "IPv6"
Write-Log "  IP publica IPv4   : $PublicIPv4" White
Write-Log "  IP publica IPv6   : $PublicIPv6" White
Write-Log ""

# 2. Pruebas de Ping
Write-Log "[2/4] Ejecutando ping (-n $PingCount) hacia $Server..." Yellow
Write-Host "  -> Ejecutando ping IPv4..." -ForegroundColor DarkGray
$Ping4 = Invoke-PingTest -IpVersion 4 -Target $Server -Count $PingCount
Write-Log ("  Ping IPv4 : {0} | Perdida: {1}" -f $Ping4.Summary, $Ping4.LossPct) White

Write-Host "  -> Ejecutando ping IPv6..." -ForegroundColor DarkGray
$Ping6 = Invoke-PingTest -IpVersion 6 -Target $Server -Count $PingCount
Write-Log ("  Ping IPv6 : {0} | Perdida: {1}" -f $Ping6.Summary, $Ping6.LossPct) White
Write-Log ""

# 3. Pruebas iperf3 IPv4
Write-Log "[3/4] Ejecutando iperf3 IPv4 (-4 -P $Streams)..." Yellow
if ($PublicIPv4 -eq "No disponible" -and -not $Ping4.Success) {
    $Down4 = [PSCustomObject]@{ Success = $false; Display = "No disponible"; ErrorInfo = "Sin conectividad IPv4" }
    $Up4   = [PSCustomObject]@{ Success = $false; Display = "No disponible"; ErrorInfo = "Sin conectividad IPv4" }
    Write-Log "  IPv4 no disponible, omitiendo iperf3 IPv4." DarkYellow
} else {
    $Down4 = Invoke-Iperf3Test -IperfPath $IperfPath -IpVersion 4 -Direction "Download" -Target $Server -PortList $Ports -ParallelStreams $Streams -Passes $MaxPasses
    Write-Log ("  Bajada IPv4 : {0}" -f $Down4.Display) $(if ($Down4.Success) { [ConsoleColor]::Green } else { [ConsoleColor]::Red })
    $Up4 = Invoke-Iperf3Test -IperfPath $IperfPath -IpVersion 4 -Direction "Upload" -Target $Server -PortList $Ports -ParallelStreams $Streams -Passes $MaxPasses
    Write-Log ("  Subida IPv4 : {0}" -f $Up4.Display) $(if ($Up4.Success) { [ConsoleColor]::Green } else { [ConsoleColor]::Red })
}
Write-Log ""

# 4. Pruebas iperf3 IPv6
Write-Log "[4/4] Ejecutando iperf3 IPv6 (-6 -P $Streams)..." Yellow
if ($PublicIPv6 -eq "No disponible" -and -not $Ping6.Success) {
    $Down6 = [PSCustomObject]@{ Success = $false; Display = "No disponible"; ErrorInfo = "Sin conectividad IPv6" }
    $Up6   = [PSCustomObject]@{ Success = $false; Display = "No disponible"; ErrorInfo = "Sin conectividad IPv6" }
    Write-Log "  IPv6 no disponible, omitiendo iperf3 IPv6." DarkYellow
} else {
    $Down6 = Invoke-Iperf3Test -IperfPath $IperfPath -IpVersion 6 -Direction "Download" -Target $Server -PortList $Ports -ParallelStreams $Streams -Passes $MaxPasses
    Write-Log ("  Bajada IPv6 : {0}" -f $Down6.Display) $(if ($Down6.Success) { [ConsoleColor]::Green } else { [ConsoleColor]::Red })
    $Up6 = Invoke-Iperf3Test -IperfPath $IperfPath -IpVersion 6 -Direction "Upload" -Target $Server -PortList $Ports -ParallelStreams $Streams -Passes $MaxPasses
    Write-Log ("  Subida IPv6 : {0}" -f $Up6.Display) $(if ($Up6.Success) { [ConsoleColor]::Green } else { [ConsoleColor]::Red })
}
Write-Log ""

# ==============================================================================
# Tabla resumen comparativa
# ==============================================================================
$SummaryRows = @(
    [PSCustomObject]@{ Metrica = "IP de salida";              IPv4 = $PublicIPv4;    IPv6 = $PublicIPv6 }
    [PSCustomObject]@{ Metrica = "Latencia Min/Avg/Max";      IPv4 = $Ping4.Summary; IPv6 = $Ping6.Summary }
    [PSCustomObject]@{ Metrica = "Perdida de paquetes";       IPv4 = $Ping4.LossPct; IPv6 = $Ping6.LossPct }
    [PSCustomObject]@{ Metrica = "Bajada (-R, -P $Streams)";  IPv4 = $Down4.Display; IPv6 = $Down6.Display }
    [PSCustomObject]@{ Metrica = "Subida (-P $Streams)";      IPv4 = $Up4.Display;   IPv6 = $Up6.Display }
)

$TableText = ($SummaryRows | Format-Table -AutoSize | Out-String).TrimEnd()

Write-Log "=========================================================================" Cyan
Write-Log "  RESUMEN COMPARATIVO: IPv4 vs IPv6" Cyan
Write-Log "=========================================================================" Cyan
foreach ($line in ($TableText -split "`r?`n")) {
    Write-Log $line White
}
Write-Log "=========================================================================" Cyan

# Detalles adicionales solo al log
Write-Log "" -NoConsole
Write-Log "--- DETALLES DE ERRORES (SI APLICA) ---" -NoConsole
if ($Down4.ErrorInfo) { Write-Log "Bajada IPv4: $($Down4.ErrorInfo)" -NoConsole }
if ($Up4.ErrorInfo)   { Write-Log "Subida IPv4: $($Up4.ErrorInfo)" -NoConsole }
if ($Down6.ErrorInfo) { Write-Log "Bajada IPv6: $($Down6.ErrorInfo)" -NoConsole }
if ($Up6.ErrorInfo)   { Write-Log "Subida IPv6: $($Up6.ErrorInfo)" -NoConsole }
Write-Log "" -NoConsole
Write-Log "--- SALIDA RAW PING IPv4 ---" -NoConsole
Write-Log $Ping4.Raw -NoConsole
Write-Log "" -NoConsole
Write-Log "--- SALIDA RAW PING IPv6 ---" -NoConsole
Write-Log $Ping6.Raw -NoConsole

$LogLines | Set-Content -Path $LogPath -Encoding UTF8
Write-Host ""
Write-Host "Log guardado en: $LogPath" -ForegroundColor Green
