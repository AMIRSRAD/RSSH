[CmdletBinding()]
param(
    [string]$ServerHost = "PC2_PUBLIC_IP",
    [int]$UserCount = 1,
    [int]$PublicPort = 443,
    [int]$TunnelPort = 31080,
    [string]$RealitySni = "www.google.com",
    [string]$RemarkPrefix = "pc1-egress",
    [string]$BundleDir = "",
    [string]$ExistingZipPath = "",
    [string]$DownloadProxy = "socks5h://127.0.0.1:10808",
    [string]$DownloadUrl = "https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-64.zip"
)

$ErrorActionPreference = "Stop"

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [string]$Value
    )

    $encoding = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($Path, $Value, $encoding)
}

function Copy-ShellScriptLf {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Source,

        [Parameter(Mandatory = $true)]
        [string]$Destination
    )

    $value = Get-Content -LiteralPath $Source -Raw
    $value = $value -replace "`r`n", "`n"
    $value = $value -replace "`r", "`n"
    Write-Utf8NoBom -Path $Destination -Value $value
}

$repoRoot = Split-Path -Parent $PSScriptRoot
if ($BundleDir -eq "") {
    $BundleDir = Join-Path $repoRoot "dist\pc2-linux-bundle"
}

$pc2LinuxDir = Join-Path $repoRoot "pc2-linux"
$pc2Dir = Join-Path $repoRoot "pc2"
$repoDownloadDir = Join-Path $repoRoot "downloads"
$repoLinuxZip = Join-Path $repoDownloadDir "Xray-linux-64.zip"
$downloadDir = Join-Path $BundleDir "downloads"
$xrayDir = Join-Path $BundleDir "xray"
$generatedDir = Join-Path $BundleDir "generated"

if ($ExistingZipPath -ne "" -and -not (Test-Path -LiteralPath $ExistingZipPath)) {
    throw "Existing Linux Xray zip was not found: $ExistingZipPath"
}

if (Test-Path -LiteralPath $BundleDir) {
    Remove-Item -LiteralPath $BundleDir -Recurse -Force
}

New-Item -ItemType Directory -Force -Path $downloadDir, $xrayDir, $generatedDir | Out-Null

$zipPath = Join-Path $downloadDir "Xray-linux-64.zip"
if ($ExistingZipPath -ne "") {
    Copy-Item -LiteralPath $ExistingZipPath -Destination $zipPath -Force
} elseif (Test-Path -LiteralPath $repoLinuxZip) {
    Write-Host "Using cached Linux Xray zip: $repoLinuxZip"
    Copy-Item -LiteralPath $repoLinuxZip -Destination $zipPath -Force
} else {
    Write-Host "Downloading Linux Xray on pc1 from $DownloadUrl"
    New-Item -ItemType Directory -Force -Path $repoDownloadDir | Out-Null
    $curlArgs = @("-L", "--fail", "--ssl-no-revoke", "-o", $zipPath)
    if ($DownloadProxy -ne "") {
        $curlArgs += @("--proxy", $DownloadProxy)
    }
    $curlArgs += $DownloadUrl
    curl.exe @curlArgs
    if ($LASTEXITCODE -ne 0) {
        throw "Linux Xray download failed with curl exit code $LASTEXITCODE"
    }
    Copy-Item -LiteralPath $zipPath -Destination $repoLinuxZip -Force
}

Expand-Archive -LiteralPath $zipPath -DestinationPath $xrayDir -Force
$xrayBinary = Join-Path $xrayDir "xray"
if (-not (Test-Path -LiteralPath $xrayBinary)) {
    throw "Linux Xray archive did not contain xray at $xrayBinary"
}

# Generate REALITY keys and config with the Windows xray already available on PC1.
$windowsXray = Join-Path $repoRoot "downloads\Xray-windows-64.zip"
$windowsXrayDir = Join-Path $env:TEMP "rssh-windows-xray-for-config"
$windowsXrayExe = Join-Path $windowsXrayDir "xray.exe"
if (-not (Test-Path -LiteralPath $windowsXrayExe)) {
    if (-not (Test-Path -LiteralPath $windowsXray)) {
        throw "Missing Windows Xray zip for config generation: $windowsXray"
    }
    New-Item -ItemType Directory -Force -Path $windowsXrayDir | Out-Null
    Expand-Archive -LiteralPath $windowsXray -DestinationPath $windowsXrayDir -Force
}

& (Join-Path $pc2Dir "Generate-XrayConfig.ps1") `
    -ServerHost $ServerHost `
    -PublicPort $PublicPort `
    -TunnelPort $TunnelPort `
    -RealityDest "$RealitySni`:443" `
    -ServerNames @($RealitySni) `
    -UserCount $UserCount `
    -RemarkPrefix $RemarkPrefix `
    -OutputDir $generatedDir `
    -XrayExe $windowsXrayExe

Copy-ShellScriptLf -Source (Join-Path $pc2LinuxDir "Run-Pc2LinuxSetup.sh") -Destination (Join-Path $BundleDir "Run-Pc2LinuxSetup.sh")
Copy-ShellScriptLf -Source (Join-Path $pc2LinuxDir "Test-Pc2LinuxTunnel.sh") -Destination (Join-Path $BundleDir "Test-Pc2LinuxTunnel.sh")
Copy-ShellScriptLf -Source (Join-Path $pc2LinuxDir "Manage-XrayUsers.sh") -Destination (Join-Path $BundleDir "Manage-XrayUsers.sh")
Copy-ShellScriptLf -Source (Join-Path $pc2LinuxDir "rssh_panel.py") -Destination (Join-Path $BundleDir "rssh_panel.py")
Write-Utf8NoBom -Path (Join-Path $BundleDir "pc1-public-key.pub") -Value ""

$readme = @"
# Linux PC2 Offline Bundle

This folder is prepared on PC1. Copy it to the Linux VPS/PC2.

On Linux PC2:

1. Extract/copy this folder.
2. Run:

   chmod +x Run-Pc2LinuxSetup.sh Test-Pc2LinuxTunnel.sh
   sudo ./Run-Pc2LinuxSetup.sh

Manage users:

   sudo ./Manage-XrayUsers.sh add ali 24 $ServerHost
   sudo ./Manage-XrayUsers.sh list
   sudo ./Manage-XrayUsers.sh remove ali

The setup also installs the manager as:

   sudo rssh-users add ali 24 $ServerHost

Local management panel:

   ssh -L 8080:127.0.0.1:8080 -p 9011 root@$ServerHost

Then open:

   http://127.0.0.1:8080

Panel password on PC2:

   sudo cat /etc/rssh-panel.password

The setup script will ask for:

- the VPS public IP/host for client links,
- PC1's public SSH key.

It installs Xray from this offline bundle, configures sshd reverse forwarding, installs the PC1 SSH public key, creates xray.service, and opens firewall ports when ufw/firewalld exists.

After PC1 starts the reverse tunnel, test:

   ./Test-Pc2LinuxTunnel.sh

Client links:

   generated/v2rayng-links.txt

Keep generated/reality-and-users.txt private.
"@
Write-Utf8NoBom -Path (Join-Path $BundleDir "README-PC2-LINUX-OFFLINE.md") -Value $readme

Write-Host "Prepared Linux PC2 offline bundle:"
Write-Host $BundleDir
