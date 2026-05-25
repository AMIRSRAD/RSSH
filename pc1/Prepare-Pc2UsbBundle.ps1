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
    [string]$ExistingOpenSshZipPath = "",
    [string]$Pc1PublicKeyPath = "",
    [string]$DownloadProxy = "socks5h://127.0.0.1:10808",
    [string]$DownloadUrl = "https://github.com/XTLS/Xray-core/releases/latest/download/Xray-windows-64.zip",
    [string]$OpenSshDownloadUrl = "https://github.com/PowerShell/Win32-OpenSSH/releases/latest/download/OpenSSH-Win64.zip"
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
if ($BundleDir -eq "") {
    $BundleDir = Join-Path $repoRoot "dist\pc2-bundle"
}
if ($ExistingOpenSshZipPath -eq "") {
    $ExistingOpenSshZipPath = Join-Path $repoRoot "downloads\OpenSSH-Win64.zip"
}

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [string]$Value
    )

    $encoding = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($Path, $Value, $encoding)
}

$pc2Dir = Join-Path $repoRoot "pc2"
$downloadDir = Join-Path $BundleDir "downloads"
$extractDir = Join-Path $BundleDir "xray"
$openSshDir = Join-Path $BundleDir "openssh"
$scriptsDir = Join-Path $BundleDir "scripts"
$generatedDir = Join-Path $BundleDir "generated"

if ($ExistingZipPath -ne "" -and -not (Test-Path -LiteralPath $ExistingZipPath)) {
    throw "Existing Xray zip was not found: $ExistingZipPath"
}

if ($ExistingOpenSshZipPath -ne "" -and -not (Test-Path -LiteralPath $ExistingOpenSshZipPath)) {
    throw "Existing OpenSSH zip was not found: $ExistingOpenSshZipPath"
}

if (Test-Path -LiteralPath $BundleDir) {
    Remove-Item -LiteralPath $BundleDir -Recurse -Force
}

New-Item -ItemType Directory -Force -Path $downloadDir, $extractDir, $openSshDir, $scriptsDir, $generatedDir | Out-Null

$zipPath = Join-Path $downloadDir "Xray-windows-64.zip"
if ($ExistingZipPath -ne "") {
    Copy-Item -LiteralPath $ExistingZipPath -Destination $zipPath -Force
} else {
    Write-Host "Downloading Xray on pc1 from $DownloadUrl"
    $curlArgs = @("-L", "--fail", "--ssl-no-revoke", "-o", $zipPath)
    if ($DownloadProxy -ne "") {
        $curlArgs += @("--proxy", $DownloadProxy)
    }

    $curlArgs += $DownloadUrl
    curl.exe @curlArgs
    if ($LASTEXITCODE -ne 0) {
        throw "Xray download failed with curl exit code $LASTEXITCODE"
    }
}

Expand-Archive -LiteralPath $zipPath -DestinationPath $extractDir -Force

$xrayExe = Join-Path $extractDir "xray.exe"
if (-not (Test-Path -LiteralPath $xrayExe)) {
    throw "Downloaded archive did not contain xray.exe at $xrayExe"
}

$openSshZipPath = Join-Path $downloadDir "OpenSSH-Win64.zip"
if ($ExistingOpenSshZipPath -ne "") {
    Copy-Item -LiteralPath $ExistingOpenSshZipPath -Destination $openSshZipPath -Force
} else {
    Write-Host "Downloading OpenSSH on pc1 from $OpenSshDownloadUrl"
    $openSshCurlArgs = @("-L", "--fail", "--ssl-no-revoke", "-o", $openSshZipPath)
    if ($DownloadProxy -ne "") {
        $openSshCurlArgs += @("--proxy", $DownloadProxy)
    }

    $openSshCurlArgs += $OpenSshDownloadUrl
    curl.exe @openSshCurlArgs
    if ($LASTEXITCODE -ne 0) {
        throw "OpenSSH download failed with curl exit code $LASTEXITCODE"
    }
}

Expand-Archive -LiteralPath $openSshZipPath -DestinationPath $openSshDir -Force
if (-not (Get-ChildItem -LiteralPath $openSshDir -Recurse -Filter "sshd.exe" -File -ErrorAction SilentlyContinue | Select-Object -First 1)) {
    throw "OpenSSH archive did not contain sshd.exe"
}

Copy-Item -LiteralPath (Join-Path $pc2Dir "Enable-OpenSshForwarding.ps1") -Destination $scriptsDir -Force
Copy-Item -LiteralPath (Join-Path $pc2Dir "Install-XrayService.ps1") -Destination $scriptsDir -Force
Copy-Item -LiteralPath (Join-Path $pc2Dir "Test-Pc2Tunnel.ps1") -Destination $scriptsDir -Force
Copy-Item -LiteralPath (Join-Path $pc2Dir "Install-FromUsbBundle.ps1") -Destination $BundleDir -Force
Copy-Item -LiteralPath (Join-Path $pc2Dir "Run-Pc2Setup.ps1") -Destination $BundleDir -Force
Copy-Item -LiteralPath (Join-Path $pc2Dir "START-PC2-SETUP.cmd") -Destination $BundleDir -Force
if ($Pc1PublicKeyPath -ne "" -and (Test-Path -LiteralPath $Pc1PublicKeyPath)) {
    Copy-Item -LiteralPath $Pc1PublicKeyPath -Destination (Join-Path $BundleDir "pc1-public-key.pub") -Force
} else {
    Write-Utf8NoBom -Path (Join-Path $BundleDir "pc1-public-key.pub") -Value ""
}

$releasePc2App = Join-Path $repoRoot "build\Release\rssh-pc2.exe"
$debugPc2App = Join-Path $repoRoot "build\Debug\rssh-pc2.exe"
if (Test-Path -LiteralPath $releasePc2App) {
    Copy-Item -LiteralPath $releasePc2App -Destination (Join-Path $BundleDir "rssh-pc2.exe") -Force
} elseif (Test-Path -LiteralPath $debugPc2App) {
    Copy-Item -LiteralPath $debugPc2App -Destination (Join-Path $BundleDir "rssh-pc2.exe") -Force
}

$bundleConfigDir = Join-Path $BundleDir "config"
New-Item -ItemType Directory -Force -Path $bundleConfigDir | Out-Null
$bundlePc2Ini = @"
[pc2]
public_host=$ServerHost
public_port=$PublicPort
ssh_port=2222
tunnel_socks_host=127.0.0.1
tunnel_socks_port=$TunnelPort
sni=$RealitySni

[paths]
bundle_root=.
xray_config=generated\config.json
client_link=generated\v2rayng-links.txt
"@
Write-Utf8NoBom -Path (Join-Path $bundleConfigDir "pc2.ini") -Value $bundlePc2Ini

& (Join-Path $pc2Dir "Generate-XrayConfig.ps1") `
    -ServerHost $ServerHost `
    -PublicPort $PublicPort `
    -TunnelPort $TunnelPort `
    -RealityDest "$RealitySni`:443" `
    -ServerNames @($RealitySni) `
    -UserCount $UserCount `
    -RemarkPrefix $RemarkPrefix `
    -OutputDir $generatedDir `
    -XrayExe $xrayExe

$offlineReadme = @"
# PC2 Offline USB Bundle

This folder was prepared on pc1 because pc2 does not have free internet access.

## On pc2

Preferred: run rssh-pc2.exe, then click **Run setup/repair** and accept the Windows administrator prompt.

Fallback: open an elevated PowerShell in this folder and run:

powershell:
Set-ExecutionPolicy -Scope Process Bypass
.\Run-Pc2Setup.ps1

Or right-click START-PC2-SETUP.cmd and choose **Run as administrator**.

That will:

- enable OpenSSH Server forwarding,
- install OpenSSH from the bundled offline package if Windows Update is unavailable,
- install pc1's SSH public key for SSH login,
- copy bundled Xray files to C:\xray,
- install/start Xray as a SYSTEM startup scheduled task,
- open the Xray public TCP port $PublicPort.

## After pc1 starts the reverse tunnel

Run:

powershell:
.\scripts\Test-Pc2Tunnel.ps1

## Client links

Import links from:

text:
generated\v2rayng-links.txt

Keep generated\reality-and-users.txt private.
"@

Write-Utf8NoBom -Path (Join-Path $BundleDir "README-PC2-OFFLINE.md") -Value $offlineReadme

Write-Host "Prepared offline pc2 USB bundle:"
Write-Host $BundleDir
if (Test-Path -LiteralPath (Join-Path $BundleDir "rssh-pc2.exe")) {
    Write-Host "Copy this folder to pc2, run rssh-pc2.exe, then click Run setup/repair and accept the admin prompt."
} else {
    Write-Host "Copy this folder to pc2, then right-click START-PC2-SETUP.cmd and choose Run as administrator."
}
