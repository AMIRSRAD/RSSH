[CmdletBinding()]
param(
    [string]$BundleRoot = "",
    [string]$InstallDir = "C:\xray",
    [string]$ServiceName = "xray",
    [int]$PublicPort = 443,
    [string]$Pc1PublicKeyPath = "",
    [string]$OpenSshBundlePath = "",
    [switch]$SkipOpenSsh
)

$ErrorActionPreference = "Stop"

function Get-ScriptDirectory {
    if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
        return $PSScriptRoot
    }

    if (-not [string]::IsNullOrWhiteSpace($PSCommandPath)) {
        return (Split-Path -Parent $PSCommandPath)
    }

    if ($MyInvocation.MyCommand.Path -and -not [string]::IsNullOrWhiteSpace($MyInvocation.MyCommand.Path)) {
        return (Split-Path -Parent $MyInvocation.MyCommand.Path)
    }

    return (Get-Location).Path
}

$scriptDirectory = Get-ScriptDirectory
if ([string]::IsNullOrWhiteSpace($BundleRoot)) {
    $BundleRoot = $scriptDirectory
}

$logPath = Join-Path $scriptDirectory ("pc2-setup-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".log")
Start-Transcript -LiteralPath $logPath -Force | Out-Null

trap {
    Write-Host ""
    Write-Host "PC2 setup failed. Log file:"
    Write-Host $logPath
    Write-Host ""
    Write-Host $_
    Stop-Transcript | Out-Null
    exit 1
}

function Assert-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw "Run this setup from an elevated PowerShell session, or right-click START-PC2-SETUP.cmd and choose Run as administrator."
    }
}

function Assert-Path {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$Description
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Missing $Description at: $Path"
    }
}

function Add-AuthorizedKey {
    param(
        [Parameter(Mandatory = $true)]
        [string]$PublicKeyPath
    )

    if (-not (Test-Path -LiteralPath $PublicKeyPath)) {
        Write-Host "No pc1 public key found at $PublicKeyPath; skipping authorized_keys update."
        return
    }

    $publicKey = (Get-Content -LiteralPath $PublicKeyPath -Raw).Trim()
    if ($publicKey -eq "") {
        Write-Host "pc1 public key file is empty; skipping authorized_keys update."
        return
    }

    $userSshDir = Join-Path $env:USERPROFILE ".ssh"
    $userAuthorizedKeys = Join-Path $userSshDir "authorized_keys"
    New-Item -ItemType Directory -Force -Path $userSshDir | Out-Null

    $existingUserKeys = ""
    if (Test-Path -LiteralPath $userAuthorizedKeys) {
        $existingUserKeys = Get-Content -LiteralPath $userAuthorizedKeys -Raw
    }

    if ($existingUserKeys -notmatch [regex]::Escape($publicKey)) {
        Add-Content -LiteralPath $userAuthorizedKeys -Value $publicKey
    }

    $adminAuthorizedKeys = "C:\ProgramData\ssh\administrators_authorized_keys"
    $existingAdminKeys = ""
    if (Test-Path -LiteralPath $adminAuthorizedKeys) {
        $existingAdminKeys = Get-Content -LiteralPath $adminAuthorizedKeys -Raw
    }

    if ($existingAdminKeys -notmatch [regex]::Escape($publicKey)) {
        Add-Content -LiteralPath $adminAuthorizedKeys -Value $publicKey
    }

    icacls.exe $adminAuthorizedKeys /inheritance:r /grant "Administrators:F" /grant "SYSTEM:F" | Out-Null

    Write-Host "Installed pc1 SSH public key for the current user and local Administrators SSH auth."
}

Assert-Admin

if ([string]::IsNullOrWhiteSpace($BundleRoot)) {
    throw "BundleRoot is empty. Run this script from the copied pc2-usb-bundle folder."
}

$resolvedBundleRoot = (Resolve-Path -LiteralPath $BundleRoot).Path
$scriptsDir = Join-Path $resolvedBundleRoot "scripts"
if (-not (Test-Path -LiteralPath $scriptsDir)) {
    $scriptsDir = $resolvedBundleRoot
}

$configPath = Join-Path $resolvedBundleRoot "generated\config.json"
$xrayPath = Join-Path $resolvedBundleRoot "xray\xray.exe"
$linksPath = Join-Path $resolvedBundleRoot "generated\v2rayng-links.txt"
if ($Pc1PublicKeyPath -eq "") {
    $Pc1PublicKeyPath = Join-Path $resolvedBundleRoot "pc1-public-key.pub"
}
if ($OpenSshBundlePath -eq "") {
    $OpenSshBundlePath = Join-Path $resolvedBundleRoot "openssh"
}

Assert-Path -Path $configPath -Description "generated Xray config"
Assert-Path -Path $xrayPath -Description "offline xray.exe"
Assert-Path -Path (Join-Path $scriptsDir "Enable-OpenSshForwarding.ps1") -Description "OpenSSH setup script"
Assert-Path -Path (Join-Path $scriptsDir "Install-XrayService.ps1") -Description "Xray service installer"

Write-Host "PC2 offline setup"
Write-Host "Bundle: $resolvedBundleRoot"
Write-Host "Xray install dir: $InstallDir"
Write-Host "Public Xray port: $PublicPort"
Write-Host ""

if (-not $SkipOpenSsh) {
    Write-Host "Step 1/4: Enabling OpenSSH Server and reverse forwarding..."
    & (Join-Path $scriptsDir "Enable-OpenSshForwarding.ps1") -OpenSshBundlePath $OpenSshBundlePath
} else {
    Write-Host "Step 1/4: Skipping OpenSSH setup."
}

Write-Host ""
Write-Host "Step 2/4: Installing pc1 SSH public key..."
Add-AuthorizedKey -PublicKeyPath $Pc1PublicKeyPath

Write-Host ""
Write-Host "Step 3/4: Installing Xray service from offline bundle..."
& (Join-Path $scriptsDir "Install-XrayService.ps1") `
    -ConfigPath $configPath `
    -InstallDir $InstallDir `
    -ServiceName $ServiceName `
    -PublicPort $PublicPort `
    -XraySourcePath $xrayPath

Write-Host ""
Write-Host "Step 4/4: Checking generated client links..."
if (Test-Path -LiteralPath $linksPath) {
    Write-Host "v2rayNG links are ready at:"
    Write-Host $linksPath
} else {
    Write-Host "No v2rayNG links file found. Xray can still run, but clients need a config."
}

Write-Host ""
Write-Host "PC2 setup complete."
Write-Host "Check Xray with:"
Write-Host "Get-ScheduledTask -TaskName 'Xray Core'"
Write-Host "netstat -ano | findstr ':443'"
Write-Host "Next on pc1: start/install the reverse SSH tunnel."
Write-Host "After pc1 tunnel is up, test on pc2 with:"
Write-Host ".\scripts\Test-Pc2Tunnel.ps1"
Write-Host "Setup log:"
Write-Host $logPath

Stop-Transcript | Out-Null
