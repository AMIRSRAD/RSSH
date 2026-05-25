[CmdletBinding()]
param(
    [string]$Pc2Host = "PC2_PUBLIC_IP_OR_HOST",
    [string]$Pc2User = "root",
    [int]$Pc2SshPort = 9011,
    [string]$IdentityFile = "$env:USERPROFILE\.ssh\pc1_manual_to_pc2_ed25519",
    [string]$Pc1SocksHost = "127.0.0.1",
    [int]$Pc1SocksPort = 10808,
    [int]$Pc2TunnelPort = 33080,
    [string]$LogFile = "logs\manual-tunnel.log",
    [string]$SessionMarker = "logs\manual-session.active"
)

$ErrorActionPreference = "Stop"

function Write-Log([string]$Message) {
    $dir = Split-Path -Parent $LogFile
    if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    "$(Get-Date -Format s) $Message" | Add-Content -LiteralPath $LogFile
}

function Get-RemoteCleanupCommand {
    $script = @'
systemctl stop personal-edge-xray.service 2>/dev/null || true
pids=$(ss -lntp 2>/dev/null | sed -n 's/.*127[.]0[.]0[.]1:__PORT__.*pid=\([0-9][0-9]*\).*/\1/p' | sort -u)
if [ -n "$pids" ]; then
  kill -9 $pids 2>/dev/null || true
fi
'@
    $script = $script.Replace("__PORT__", [string]$Pc2TunnelPort)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($script)
    $encoded = [Convert]::ToBase64String($bytes)
    "printf '%s' '$encoded' | base64 -d | bash"
}

Write-Log "manual close requested"

Remove-Item -LiteralPath $SessionMarker -Force -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process | Where-Object {
    $_.Name -like "powershell*" -and
    $_.CommandLine -like "*Watch-ManualTunnel.ps1*" -and
    $_.CommandLine -like "*-Pc2TunnelPort $Pc2TunnelPort*"
} | ForEach-Object {
    Stop-Process -Id $_.ProcessId -Force
}

Get-CimInstance Win32_Process | Where-Object {
    $_.Name -like "ssh*" -and (
        $_.CommandLine -like "*-R 127.0.0.1:$Pc2TunnelPort`:$Pc1SocksHost`:$Pc1SocksPort*" -or
        $_.CommandLine -like "*127.0.0.1:$Pc2TunnelPort*"
    )
} | ForEach-Object {
    Stop-Process -Id $_.ProcessId -Force
}

$remoteCleanup = Get-RemoteCleanupCommand
& ssh.exe -i $IdentityFile -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 -p $Pc2SshPort "$Pc2User@$Pc2Host" $remoteCleanup | Out-Null

Write-Log "manual tunnel closed"
Write-Output "Manual tunnel closed."

