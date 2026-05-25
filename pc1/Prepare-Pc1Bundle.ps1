[CmdletBinding()]
param(
    [string]$BundleDir = "",
    [string]$Pc2Host = "PC2_PUBLIC_IP_OR_HOST",
    [string]$Pc2User = "root",
    [int]$Pc2SshPort = 9011,
    [int]$Pc1SocksPort = 10808,
    [int]$Pc2TunnelPort = 31080
)

$ErrorActionPreference = "Stop"

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$Value
    )

    $encoding = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($Path, $Value, $encoding)
}

$repoRoot = Split-Path -Parent $PSScriptRoot
if ($BundleDir -eq "") {
    $BundleDir = Join-Path $repoRoot "dist\pc1-bundle"
}

if (Test-Path -LiteralPath $BundleDir) {
    Remove-Item -LiteralPath $BundleDir -Recurse -Force
}

$configDir = Join-Path $BundleDir "config"
$pc1Dir = Join-Path $BundleDir "pc1"
$toolsDir = Join-Path $BundleDir "tools"
$logsDir = Join-Path $BundleDir "logs"
New-Item -ItemType Directory -Force -Path $configDir, $pc1Dir, $toolsDir, $logsDir | Out-Null

$releasePc1App = Join-Path $repoRoot "build\Release\rssh-pc1.exe"
$debugPc1App = Join-Path $repoRoot "build\Debug\rssh-pc1.exe"
if (Test-Path -LiteralPath $releasePc1App) {
    Copy-Item -LiteralPath $releasePc1App -Destination (Join-Path $BundleDir "rssh-pc1.exe") -Force
} elseif (Test-Path -LiteralPath $debugPc1App) {
    Copy-Item -LiteralPath $debugPc1App -Destination (Join-Path $BundleDir "rssh-pc1.exe") -Force
} else {
    throw "rssh-pc1.exe was not found. Build the app first."
}

Copy-Item -LiteralPath (Join-Path $repoRoot "pc1\Start-ReverseTunnel.ps1") -Destination $pc1Dir -Force
Copy-Item -LiteralPath (Join-Path $repoRoot "pc1\Watch-ReverseTunnel.ps1") -Destination $pc1Dir -Force
Copy-Item -LiteralPath (Join-Path $repoRoot "pc1\Test-Pc1V2raySocks.ps1") -Destination $pc1Dir -Force
Copy-Item -LiteralPath (Join-Path $repoRoot "pc1\Install-ReverseTunnelTask.ps1") -Destination $pc1Dir -Force
Copy-Item -LiteralPath (Join-Path $repoRoot "pc1\Build-SocksConnect.ps1") -Destination $pc1Dir -Force
if (Test-Path -LiteralPath (Join-Path $repoRoot "tools\socks-connect.exe")) {
    Copy-Item -LiteralPath (Join-Path $repoRoot "tools\socks-connect.exe") -Destination $toolsDir -Force
}

$pc1Ini = @"
[pc1]
pc1_socks_host=127.0.0.1
pc1_socks_port=$Pc1SocksPort
upstream_profile=v2rayn
warp_socks_host=127.0.0.1
warp_socks_port=40000
ssh_proxy_enabled=0
ssh_proxy_host=127.0.0.1
ssh_proxy_port=40000
auto_restart_tunnel=1
tunnel_bind_host=127.0.0.1
pc2_tunnel_port=$Pc2TunnelPort

[pc2]
host=$Pc2Host
user=$Pc2User
ssh_port=$Pc2SshPort
identity_file=%USERPROFILE%\.ssh\pc1_to_pc2_rssh_ed25519

[paths]
repo_root=
startup_launcher=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\PC1 Reverse SSH Tunnel To PC2.cmd
log_file=logs\reverse-tunnel-ui.log
client_link=
"@
Write-Utf8NoBom -Path (Join-Path $configDir "pc1.ini") -Value $pc1Ini

$readme = @"
# PC1 RSSH Bundle

Run rssh-pc1.exe.

On first launch the app asks for PC2 host, PC2 SSH user, SSH port, and SSH key path when these values are missing.

Default upstream is v2rayNG local SOCKS at 127.0.0.1:10808.

Optional WARP profile:
- Enable WARP local proxy on PC1.
- Set pc1_socks_port to the WARP local SOCKS port, usually 40000.
- Set upstream_profile=warp.
- Keep ssh_proxy_enabled=0 unless you intentionally want the SSH connection to PC2 to also go through WARP.

Use Copy PC1 public key in the app, then paste that key into the PC2 app when PC2 asks for it.
"@
Write-Utf8NoBom -Path (Join-Path $BundleDir "README-PC1.md") -Value $readme

Write-Host "Prepared PC1 bundle:"
Write-Host $BundleDir

