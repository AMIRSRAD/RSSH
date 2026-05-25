[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Pc2Host,

    [Parameter(Mandatory = $true)]
    [string]$Pc2User,

    [int]$Pc2SshPort = 2222,
    [string]$Pc1SocksHost = "127.0.0.1",
    [int]$Pc1SocksPort = 10808,
    [int]$Pc2TunnelPort = 31080,
    [string]$IdentityFile = "",
    [string]$SocksProxyHost = "",
    [int]$SocksProxyPort = 0,
    [int]$IntervalSeconds = 15,
    [string]$LogFile = ""
)

$ErrorActionPreference = "Continue"

function Write-Log {
    param([string]$Message)
    if ($LogFile -eq "") { return }
    $dir = Split-Path -Parent $LogFile
    if ($dir -ne "" -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    Add-Content -LiteralPath $LogFile -Value ("[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message)
}

function Test-Tcp {
    param([string]$HostName, [int]$Port)
    try {
        $client = [Net.Sockets.TcpClient]::new()
        $async = $client.BeginConnect($HostName, $Port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne(3000)) {
            $client.Close()
            return $false
        }
        $client.EndConnect($async)
        $client.Close()
        return $true
    } catch {
        return $false
    }
}

function Get-TunnelProcess {
    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Where-Object {
            $_.Name -like "ssh*" -and
            $_.CommandLine -like "*-R 127.0.0.1:$Pc2TunnelPort`:127.0.0.1:$Pc1SocksPort*"
        } |
        Select-Object -First 1
}

$scriptPath = Join-Path $PSScriptRoot "Start-ReverseTunnel.ps1"
Write-Log "Watchdog started for $Pc2User@$Pc2Host`:$Pc2SshPort"

while ($true) {
    try {
        if (-not (Test-Tcp -HostName $Pc1SocksHost -Port $Pc1SocksPort)) {
            Write-Log "pc1 upstream SOCKS $Pc1SocksHost`:$Pc1SocksPort is not reachable"
            Start-Sleep -Seconds $IntervalSeconds
            continue
        }

        if (-not (Test-Tcp -HostName $Pc2Host -Port $Pc2SshPort)) {
            Write-Log "pc2 SSH $Pc2Host`:$Pc2SshPort is not reachable"
            Start-Sleep -Seconds $IntervalSeconds
            continue
        }

        if (-not (Get-TunnelProcess)) {
            Write-Log "Tunnel missing; starting"
            $args = @(
                "-NoProfile", "-ExecutionPolicy", "Bypass",
                "-File", $scriptPath,
                "-Pc2Host", $Pc2Host,
                "-Pc2User", $Pc2User,
                "-Pc2SshPort", $Pc2SshPort,
                "-Pc1SocksHost", $Pc1SocksHost,
                "-Pc1SocksPort", $Pc1SocksPort,
                "-Pc2TunnelPort", $Pc2TunnelPort
            )
            if ($IdentityFile -ne "") {
                $args += @("-IdentityFile", $IdentityFile)
            }
            if ($SocksProxyHost -ne "" -and $SocksProxyPort -gt 0) {
                $args += @("-SocksProxyHost", $SocksProxyHost, "-SocksProxyPort", $SocksProxyPort)
            }
            Start-Process -WindowStyle Hidden -FilePath powershell.exe -ArgumentList $args -WorkingDirectory (Split-Path -Parent $PSScriptRoot)
        }
    } catch {
        Write-Log ("Watchdog error: " + $_.Exception.Message)
    }

    Start-Sleep -Seconds $IntervalSeconds
}
