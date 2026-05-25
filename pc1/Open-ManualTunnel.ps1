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
    [switch]$SkipWatch
)

$ErrorActionPreference = "Stop"

function Write-Log([string]$Message) {
    $dir = Split-Path -Parent $LogFile
    if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    "$(Get-Date -Format s) $Message" | Add-Content -LiteralPath $LogFile
}

function Invoke-Ssh([string]$Command, [int]$TimeoutSeconds = 20) {
    $args = @(
        "-i", $IdentityFile,
        "-o", "BatchMode=yes",
        "-o", "StrictHostKeyChecking=accept-new",
        "-o", "ConnectTimeout=8",
        "-p", $Pc2SshPort,
        "$Pc2User@$Pc2Host",
        $Command
    )
    & ssh.exe @args
    if ($LASTEXITCODE -ne 0) {
        throw "ssh command failed with exit code $LASTEXITCODE"
    }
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

Write-Log "manual open requested"

$localOk = Test-NetConnection -ComputerName $Pc1SocksHost -Port $Pc1SocksPort -InformationLevel Quiet
if (-not $localOk) {
    throw "PC1 SOCKS is not listening on $Pc1SocksHost`:$Pc1SocksPort"
}

Invoke-Ssh (Get-RemoteCleanupCommand)

$existing = Get-CimInstance Win32_Process | Where-Object {
    $_.Name -like "ssh*" -and $_.CommandLine -like "*-R 127.0.0.1:$Pc2TunnelPort`:$Pc1SocksHost`:$Pc1SocksPort*"
}
if ($existing) {
    $existing | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
}

$sshArgs = @(
    "-N",
    "-o", "ExitOnForwardFailure=yes",
    "-o", "StrictHostKeyChecking=accept-new",
    "-o", "ServerAliveInterval=30",
    "-o", "ServerAliveCountMax=3",
    "-i", $IdentityFile,
    "-p", $Pc2SshPort,
    "-R", "127.0.0.1:$Pc2TunnelPort`:$Pc1SocksHost`:$Pc1SocksPort",
    "$Pc2User@$Pc2Host"
)

$sshOutLog = [System.IO.Path]::ChangeExtension($LogFile, ".ssh.out.log")
$sshErrLog = [System.IO.Path]::ChangeExtension($LogFile, ".ssh.err.log")
Start-Process -FilePath "ssh.exe" -ArgumentList $sshArgs -WindowStyle Hidden -RedirectStandardOutput $sshOutLog -RedirectStandardError $sshErrLog | Out-Null

for ($i = 0; $i -lt 12; $i++) {
    Start-Sleep -Milliseconds 500
    $check = & ssh.exe -i $IdentityFile -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 -p $Pc2SshPort "$Pc2User@$Pc2Host" "sh -lc 'ss -lnt 2>/dev/null | grep -q 127.0.0.1:$Pc2TunnelPort'" 2>$null
    if ($LASTEXITCODE -eq 0) { break }
    if ($i -eq 11) { throw "Reverse tunnel did not open on PC2 127.0.0.1:$Pc2TunnelPort" }
}

Invoke-Ssh "sh -lc 'systemctl start personal-edge-xray.service'"
for ($i = 0; $i -lt 12; $i++) {
    Start-Sleep -Milliseconds 500
    & ssh.exe -i $IdentityFile -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 -p $Pc2SshPort "$Pc2User@$Pc2Host" "sh -lc 'ss -lntp 2>/dev/null | grep -q :$PublicPort'" 2>$null
    if ($LASTEXITCODE -eq 0) { break }
    if ($i -eq 11) { throw "Personal Xray did not open public port $PublicPort" }
}
Write-Log "manual tunnel open; public=$PublicPort tunnel=$Pc2TunnelPort"
if (-not $SkipWatch) {
    $markerDir = Split-Path -Parent $SessionMarker
    if ($markerDir) { New-Item -ItemType Directory -Force -Path $markerDir | Out-Null }
    "active $(Get-Date -Format s)" | Set-Content -LiteralPath $SessionMarker

    $watchScript = Join-Path $PSScriptRoot "Watch-ManualTunnel.ps1"
    $watching = Get-CimInstance Win32_Process | Where-Object {
        $_.Name -like "powershell*" -and
        $_.CommandLine -like "*Watch-ManualTunnel.ps1*" -and
        $_.CommandLine -like "*-Pc2TunnelPort $Pc2TunnelPort*"
    } | Select-Object -First 1

    if (-not $watching -and (Test-Path -LiteralPath $watchScript)) {
        $watchArgs = @(
            "-NoProfile", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden",
            "-File", $watchScript,
            "-Pc2Host", $Pc2Host,
            "-Pc2User", $Pc2User,
            "-Pc2SshPort", $Pc2SshPort,
            "-IdentityFile", $IdentityFile,
            "-Pc1SocksHost", $Pc1SocksHost,
            "-Pc1SocksPort", $Pc1SocksPort,
            "-Pc2TunnelPort", $Pc2TunnelPort,
            "-PublicPort", $PublicPort,
            "-LogFile", $LogFile,
            "-SessionMarker", $SessionMarker
        )
        Start-Process -FilePath "powershell.exe" -ArgumentList $watchArgs -WindowStyle Hidden | Out-Null
        Write-Log "manual watcher launch requested"
    }
}
Write-Output "Manual tunnel open. Personal Xray is listening on $Pc2Host`:$PublicPort."

