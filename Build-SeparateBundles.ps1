[CmdletBinding()]
param(
    [string]$Pc2PublicHost = "PC2_PUBLIC_IP",
    [int]$PublicPort = 443,
    [int]$TunnelPort = 31080,
    [string]$RealitySni = "www.google.com",
    [switch]$IncludeLinuxPc2,
    [int]$UserCount = 1
)

$ErrorActionPreference = "Stop"
$root = $PSScriptRoot

cmake --build (Join-Path $root "build") --config Release

& (Join-Path $root "pc1\Prepare-Pc1Bundle.ps1")
& (Join-Path $root "pc1\Prepare-Pc2UsbBundle.ps1") `
    -ServerHost $Pc2PublicHost `
    -PublicPort $PublicPort `
    -TunnelPort $TunnelPort `
    -RealitySni $RealitySni `
    -UserCount $UserCount `
    -ExistingZipPath (Join-Path $root "downloads\Xray-windows-64.zip")

if ($IncludeLinuxPc2) {
    & (Join-Path $root "pc1\Prepare-Pc2LinuxBundle.ps1") `
        -ServerHost $Pc2PublicHost `
        -PublicPort $PublicPort `
        -TunnelPort $TunnelPort `
        -RealitySni $RealitySni `
        -UserCount $UserCount
}

Write-Host ""
Write-Host "Separate bundles are ready:"
Write-Host (Join-Path $root "dist\pc1-bundle")
Write-Host (Join-Path $root "dist\pc2-bundle")
if ($IncludeLinuxPc2) {
    Write-Host (Join-Path $root "dist\pc2-linux-bundle")
}
