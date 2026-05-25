[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ConfigPath,

    [string]$InstallDir = "C:\xray",
    [string]$ServiceName = "xray",
    [int]$PublicPort = 443,
    [string]$XraySourcePath = "",
    [string]$DownloadUrl = "https://github.com/XTLS/Xray-core/releases/latest/download/Xray-windows-64.zip",
    [switch]$AllowDownload
)

$ErrorActionPreference = "Stop"

function Assert-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw "Run this script from an elevated PowerShell session."
    }
}

function Remove-OldXrayService {
    param([string]$Name)

    $existing = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $existing) {
        return
    }

    Write-Host "Removing old Windows service: $Name"
    sc.exe stop $Name | Out-Host
    Start-Sleep -Seconds 2
    sc.exe delete $Name | Out-Host

    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Seconds 1
        if ($null -eq (Get-Service -Name $Name -ErrorAction SilentlyContinue)) {
            return
        }
    }

    Write-Host "Old service $Name still appears in service list. Continuing with scheduled task install."
}

Assert-Admin

$resolvedConfig = (Resolve-Path -LiteralPath $ConfigPath).Path
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

$xrayExe = Join-Path $InstallDir "xray.exe"
if (-not (Test-Path -LiteralPath $xrayExe)) {
    $candidateSources = @()
    if ($XraySourcePath -ne "") {
        $candidateSources += $XraySourcePath
    }

    $candidateSources += @(
        (Join-Path $PSScriptRoot "xray.exe"),
        (Join-Path $PSScriptRoot "xray\xray.exe"),
        (Join-Path $PSScriptRoot "..\xray\xray.exe")
    )

    $sourceXray = $candidateSources |
        Where-Object { Test-Path -LiteralPath $_ } |
        Select-Object -First 1

    if ($null -ne $sourceXray) {
        $sourceDir = Split-Path -Parent $sourceXray
        Get-ChildItem -LiteralPath $sourceDir -Force |
            Copy-Item -Destination $InstallDir -Recurse -Force
    } elseif ($AllowDownload) {
        $zipPath = Join-Path $env:TEMP "xray-windows-64.zip"
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Write-Host "Downloading Xray from $DownloadUrl"
        Invoke-WebRequest -UseBasicParsing -Uri $DownloadUrl -OutFile $zipPath
        Expand-Archive -LiteralPath $zipPath -DestinationPath $InstallDir -Force
    } else {
        throw "xray.exe is missing. Put the offline bundle's xray folder beside this script, or pass -XraySourcePath. This pc2 installer does not download unless -AllowDownload is specified."
    }
}

if (-not (Test-Path -LiteralPath $xrayExe)) {
    throw "xray.exe was not found at $xrayExe after install."
}

Write-Host "Testing Xray config..."
& $xrayExe run -test -config $resolvedConfig
if ($LASTEXITCODE -ne 0) {
    throw "Xray config test failed."
}

Remove-OldXrayService -Name $ServiceName

$taskName = "Xray Core"
$existingTask = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if ($null -ne $existingTask) {
    Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
}

$action = New-ScheduledTaskAction -Execute $xrayExe -Argument "run -config `"$resolvedConfig`""
$trigger = New-ScheduledTaskTrigger -AtStartup
$principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Days 365) `
    -RestartCount 999 `
    -RestartInterval (New-TimeSpan -Minutes 1)

Register-ScheduledTask `
    -TaskName $taskName `
    -Action $action `
    -Trigger $trigger `
    -Principal $principal `
    -Settings $settings `
    -Force | Out-Null

$ruleName = "Xray VLESS REALITY $PublicPort"
$oldRule = Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
if ($null -eq $oldRule) {
    New-NetFirewallRule `
        -DisplayName $ruleName `
        -Direction Inbound `
        -Action Allow `
        -Protocol TCP `
        -LocalPort $PublicPort | Out-Null
}

Start-ScheduledTask -TaskName $taskName
Start-Sleep -Seconds 2

$task = Get-ScheduledTask -TaskName $taskName
Write-Host "Installed and started scheduled task: $taskName ($($task.State))"
Write-Host "Opened TCP firewall port: $PublicPort"
