[CmdletBinding()]
param(
    [string]$BundleRoot = "",
    [string]$InstallDir = "C:\xray",
    [string]$ServiceName = "xray",
    [int]$PublicPort = 443,
    [switch]$SkipOpenSsh
)

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($BundleRoot)) {
    if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
        $BundleRoot = $PSScriptRoot
    } elseif (-not [string]::IsNullOrWhiteSpace($PSCommandPath)) {
        $BundleRoot = Split-Path -Parent $PSCommandPath
    } else {
        $BundleRoot = (Get-Location).Path
    }
}

$scriptsDir = Join-Path $BundleRoot "scripts"
$configPath = Join-Path $BundleRoot "generated\config.json"
$xrayPath = Join-Path $BundleRoot "xray\xray.exe"

if (-not (Test-Path -LiteralPath $scriptsDir)) {
    $scriptsDir = $BundleRoot
}

if (-not (Test-Path -LiteralPath $configPath)) {
    throw "Missing generated config: $configPath"
}

if (-not (Test-Path -LiteralPath $xrayPath)) {
    throw "Missing offline Xray executable: $xrayPath"
}

if (-not $SkipOpenSsh) {
    & (Join-Path $scriptsDir "Enable-OpenSshForwarding.ps1")
}

& (Join-Path $scriptsDir "Install-XrayService.ps1") `
    -ConfigPath $configPath `
    -InstallDir $InstallDir `
    -ServiceName $ServiceName `
    -PublicPort $PublicPort `
    -XraySourcePath $xrayPath

Write-Host "Offline pc2 install complete."
Write-Host "After pc1 starts the reverse SSH tunnel, test with:"
Write-Host ".\scripts\Test-Pc2Tunnel.ps1"
