[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Pc2Host,

    [Parameter(Mandatory = $true)]
    [string]$Pc2User,

    [string]$Pc1SocksHost = "127.0.0.1",
    [int]$Pc1SocksPort = 10808,
    [int]$Pc2TunnelPort = 31080,
    [int]$Pc2SshPort = 22,
    [string]$IdentityFile = "",
    [string]$SocksProxyHost = "",
    [int]$SocksProxyPort = 10808,
    [string]$TaskName = "PC1 Reverse SSH Tunnel To PC2",
    [switch]$AtStartup
)

$ErrorActionPreference = "Stop"

$scriptPath = Join-Path $PSScriptRoot "Start-ReverseTunnel.ps1"
if (-not (Test-Path -LiteralPath $scriptPath)) {
    throw "Missing script: $scriptPath"
}

$taskArgs = @(
    "-NoProfile",
    "-ExecutionPolicy", "Bypass",
    "-File", "`"$scriptPath`"",
    "-Pc2Host", "`"$Pc2Host`"",
    "-Pc2User", "`"$Pc2User`"",
    "-Pc1SocksHost", "`"$Pc1SocksHost`"",
    "-Pc1SocksPort", $Pc1SocksPort,
    "-Pc2TunnelPort", $Pc2TunnelPort,
    "-Pc2SshPort", $Pc2SshPort
)

if ($IdentityFile -ne "") {
    $taskArgs += @("-IdentityFile", "`"$IdentityFile`"")
}

if ($SocksProxyHost -ne "") {
    $taskArgs += @("-SocksProxyHost", "`"$SocksProxyHost`"", "-SocksProxyPort", $SocksProxyPort)
}

$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument ($taskArgs -join " ")
if ($AtStartup) {
    $trigger = New-ScheduledTaskTrigger -AtStartup
} else {
    $trigger = New-ScheduledTaskTrigger -AtLogOn
}

$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$principal = New-ScheduledTaskPrincipal -UserId $currentUser -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Days 365) `
    -RestartCount 999 `
    -RestartInterval (New-TimeSpan -Minutes 1)

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $action `
    -Trigger $trigger `
    -Principal $principal `
    -Settings $settings `
    -Force | Out-Null

Write-Host "Installed scheduled task: $TaskName"
Write-Host "Start it now with:"
Write-Host "Start-ScheduledTask -TaskName `"$TaskName`""
