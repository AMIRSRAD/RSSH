[CmdletBinding()]
param(
    [string]$Pc2Host = "PC2_PUBLIC_IP_OR_HOST",
    [string]$Pc2User = "root",
    [int]$Pc2SshPort = 9011,
    [string]$IdentityFile = "$env:USERPROFILE\.ssh\pc1_manual_to_pc2_ed25519",
    [string]$Pc1SocksHost = "127.0.0.1",
    [int]$Pc1SocksPort = 10808,
    [int]$Pc2TunnelPort = 33080,
    [int]$PublicPort = 9444,
    [string]$LogFile = "logs\manual-tunnel.log",
    [string]$SessionMarker = "logs\manual-session.active",
    [int]$IntervalSeconds = 20
)

$ErrorActionPreference = "Stop"
$ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$OpenScript = Join-Path $ScriptRoot "Open-ManualTunnel.ps1"

function Write-Log([string]$Message) {
    $dir = Split-Path -Parent $LogFile
    if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    "$(Get-Date -Format s) $Message" | Add-Content -LiteralPath $LogFile
}

function Test-LocalTunnelProcess {
    $pattern = "*-R 127.0.0.1:$Pc2TunnelPort`:$Pc1SocksHost`:$Pc1SocksPort*"
    $p = Get-CimInstance Win32_Process | Where-Object {
        $_.Name -eq "ssh.exe" -and $_.CommandLine -like $pattern
    } | Select-Object -First 1
    return [bool]$p
}

function Test-RemoteTunnelEgress {
    $out = & ssh.exe -i $IdentityFile `
        -o BatchMode=yes `
        -o StrictHostKeyChecking=accept-new `
        -o ConnectTimeout=6 `
        -p $Pc2SshPort `
        "$Pc2User@$Pc2Host" `
        "curl -sS --proxy socks5h://127.0.0.1:$Pc2TunnelPort --max-time 10 https://ifconfig.me" 2>$null
    return ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace(($out | Select-Object -First 1)))
}

function Repair-Tunnel {
    Write-Log "manual watcher repair requested"
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $OpenScript `
        -Pc2Host $Pc2Host `
        -Pc2User $Pc2User `
        -Pc2SshPort $Pc2SshPort `
        -IdentityFile $IdentityFile `
        -Pc1SocksHost $Pc1SocksHost `
        -Pc1SocksPort $Pc1SocksPort `
        -Pc2TunnelPort $Pc2TunnelPort `
        -PublicPort $PublicPort `
        -LogFile $LogFile `
        -SessionMarker $SessionMarker `
        -SkipWatch | Out-Null
}

Write-Log "manual watcher started"
while (Test-Path -LiteralPath $SessionMarker) {
    try {
        $localSocks = Test-NetConnection -ComputerName $Pc1SocksHost -Port $Pc1SocksPort -InformationLevel Quiet
        if (-not $localSocks) {
            Write-Log "manual watcher waiting; local socks unavailable"
            Start-Sleep -Seconds $IntervalSeconds
            continue
        }

        if (-not (Test-LocalTunnelProcess)) {
            Write-Log "manual watcher detected missing local ssh tunnel"
            Repair-Tunnel
        } elseif (-not (Test-RemoteTunnelEgress)) {
            Write-Log "manual watcher detected remote socks failure"
            Repair-Tunnel
        }
    } catch {
        Write-Log "manual watcher error: $($_.Exception.Message)"
    }
    Start-Sleep -Seconds $IntervalSeconds
}
Write-Log "manual watcher stopped"

