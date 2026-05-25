[CmdletBinding()]
param(
    [int]$SshPort = 22,
    [string]$OpenSshBundlePath = "",
    [string]$OpenSshInstallDir = "C:\OpenSSH"
)

$ErrorActionPreference = "Stop"

function Assert-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw "Run this script from an elevated PowerShell session."
    }
}

function Set-SshdDirective {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [AllowEmptyString()]
        [string[]]$Lines,

        [Parameter(Mandatory = $true)]
        [string]$Name,

        [Parameter(Mandatory = $true)]
        [string]$Value
    )

    $pattern = "^\s*#?\s*$([regex]::Escape($Name))\s+"
    $updated = $false
    $result = @()
    foreach ($line in @($Lines)) {
        if ($null -eq $line) {
            continue
        }

        if ($line -match $pattern) {
            if (-not $updated) {
                $result += "$Name $Value"
                $updated = $true
            }
        } else {
            $result += $line
        }
    }

    if (-not $updated) {
        $result += "$Name $Value"
    }

    return $result
}

function Find-OpenSshRoot {
    param([string]$Root)

    if ([string]::IsNullOrWhiteSpace($Root) -or -not (Test-Path -LiteralPath $Root)) {
        return $null
    }

    if ((Test-Path -LiteralPath (Join-Path $Root "sshd.exe")) -and
        (Test-Path -LiteralPath (Join-Path $Root "install-sshd.ps1"))) {
        return (Resolve-Path -LiteralPath $Root).Path
    }

    $candidate = Get-ChildItem -LiteralPath $Root -Directory -Recurse -ErrorAction SilentlyContinue |
        Where-Object {
            (Test-Path -LiteralPath (Join-Path $_.FullName "sshd.exe")) -and
            (Test-Path -LiteralPath (Join-Path $_.FullName "install-sshd.ps1"))
        } |
        Select-Object -First 1

    if ($null -eq $candidate) {
        return $null
    }

    return $candidate.FullName
}

function Install-BundledOpenSsh {
    param(
        [Parameter(Mandatory = $true)]
        [string]$BundlePath,

        [Parameter(Mandatory = $true)]
        [string]$InstallDir
    )

    $sourceRoot = Find-OpenSshRoot -Root $BundlePath
    if ($null -eq $sourceRoot) {
        throw "OpenSSH Server is not installed and no valid offline OpenSSH bundle was found at: $BundlePath"
    }

    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    Get-ChildItem -LiteralPath $sourceRoot -Force |
        Copy-Item -Destination $InstallDir -Recurse -Force

    $installer = Join-Path $InstallDir "install-sshd.ps1"
    if (-not (Test-Path -LiteralPath $installer)) {
        throw "Bundled OpenSSH installer not found after copy: $installer"
    }

    Write-Host "Installing OpenSSH Server from offline bundle: $sourceRoot"
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer
    if ($LASTEXITCODE -ne 0) {
        throw "Offline OpenSSH install failed with exit code $LASTEXITCODE"
    }

    return $InstallDir
}

function Get-SshKeygenPath {
    param([string]$InstallDir)

    $bundled = Join-Path $InstallDir "ssh-keygen.exe"
    if (Test-Path -LiteralPath $bundled) {
        return $bundled
    }

    $command = Get-Command ssh-keygen.exe -ErrorAction SilentlyContinue
    if ($null -ne $command) {
        return $command.Source
    }

    return $null
}

function Repair-OpenSshPermissions {
    param([string]$InstallDir)

    $fixHost = Join-Path $InstallDir "FixHostFilePermissions.ps1"
    if (Test-Path -LiteralPath $fixHost) {
        $oldConfirmPreference = $ConfirmPreference
        try {
            $ConfirmPreference = "None"
            & $fixHost -Confirm:$false | Out-Host
        } finally {
            $ConfirmPreference = $oldConfirmPreference
        }
    }
}

Assert-Admin

$service = Get-Service -Name sshd -ErrorAction SilentlyContinue
if ($null -eq $service) {
    try {
        $capability = Get-WindowsCapability -Online -Name "OpenSSH.Server~~~~0.0.1.0"
        if ($capability.State -ne "Installed") {
            Add-WindowsCapability -Online -Name "OpenSSH.Server~~~~0.0.1.0" | Out-Null
        }
    } catch {
        Write-Host "Windows capability install failed, trying offline OpenSSH bundle."
        Write-Host $_
    }
}

$service = Get-Service -Name sshd -ErrorAction SilentlyContinue
if ($null -eq $service) {
    $OpenSshInstallDir = Install-BundledOpenSsh -BundlePath $OpenSshBundlePath -InstallDir $OpenSshInstallDir
}

Set-Service -Name sshd -StartupType Automatic

$configPath = "C:\ProgramData\ssh\sshd_config"
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $configPath) | Out-Null

if (-not (Test-Path -LiteralPath $configPath)) {
    $defaultConfig = Join-Path $OpenSshInstallDir "sshd_config_default"
    if (Test-Path -LiteralPath $defaultConfig) {
        Copy-Item -LiteralPath $defaultConfig -Destination $configPath -Force
    } else {
        Set-Content -LiteralPath $configPath -Encoding ASCII -Value @(
            "PubkeyAuthentication yes",
            "PasswordAuthentication yes",
            "AuthorizedKeysFile .ssh/authorized_keys",
            "Subsystem sftp sftp-server.exe"
        )
    }
}

$lines = @(Get-Content -LiteralPath $configPath -ErrorAction SilentlyContinue)
$lines = Set-SshdDirective -Lines $lines -Name "AllowTcpForwarding" -Value "yes"

$sftpServer = Join-Path $OpenSshInstallDir "sftp-server.exe"
if (Test-Path -LiteralPath $sftpServer) {
    $lines = Set-SshdDirective -Lines $lines -Name "Subsystem" -Value "sftp `"$sftpServer`""
}

$encoding = [System.Text.UTF8Encoding]::new($false)
[System.IO.File]::WriteAllLines($configPath, $lines, $encoding)

$sshKeygen = Get-SshKeygenPath -InstallDir $OpenSshInstallDir
if ($null -ne $sshKeygen) {
    & $sshKeygen -A | Out-Host
}

Repair-OpenSshPermissions -InstallDir $OpenSshInstallDir

$ruleName = "OpenSSH Server TCP $SshPort"
$oldRule = Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
if ($null -eq $oldRule) {
    New-NetFirewallRule `
        -DisplayName $ruleName `
        -Direction Inbound `
        -Action Allow `
        -Protocol TCP `
        -LocalPort $SshPort | Out-Null
}

Start-Service -Name sshd

Write-Host "OpenSSH Server is enabled."
Write-Host "Updated $configPath with: AllowTcpForwarding yes"
Write-Host "Opened TCP firewall port: $SshPort"
