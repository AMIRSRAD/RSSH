[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Pc2Host,

    [Parameter(Mandatory = $true)]
    [string]$Pc2User,

    [int]$Pc1SocksPort = 10808,
    [int]$Pc2TunnelPort = 31080,
    [int]$Pc2SshPort = 22,
    [string]$Pc1SocksHost = "127.0.0.1",
    [string]$Pc2TunnelHost = "127.0.0.1",
    [string]$IdentityFile = "",
    [string]$SocksProxyHost = "",
    [int]$SocksProxyPort = 10808,
    [string]$SocksConnectPath = "",
    [int]$ServerAliveInterval = 30,
    [int]$ServerAliveCountMax = 3,
    [switch]$ClearStaleRemote = $true
)

$ErrorActionPreference = "Stop"

if ($SocksConnectPath -eq "") {
    $SocksConnectPath = Join-Path (Split-Path -Parent $PSScriptRoot) "tools\socks-connect.exe"
}

$ssh = Get-Command ssh.exe -ErrorAction Stop
$target = "$Pc2User@$Pc2Host"
$reverse = "$Pc2TunnelHost`:$Pc2TunnelPort`:$Pc1SocksHost`:$Pc1SocksPort"

$args = @(
    "-N",
    "-o", "ExitOnForwardFailure=yes",
    "-o", "StrictHostKeyChecking=accept-new",
    "-o", "ServerAliveInterval=$ServerAliveInterval",
    "-o", "ServerAliveCountMax=$ServerAliveCountMax",
    "-p", $Pc2SshPort,
    "-R", $reverse
)

if ($IdentityFile -ne "") {
    $args += @("-i", $IdentityFile)
}

if ($SocksProxyHost -ne "") {
    if (-not (Test-Path -LiteralPath $SocksConnectPath)) {
        & (Join-Path $PSScriptRoot "Build-SocksConnect.ps1") -OutputPath $SocksConnectPath
    }

    $resolvedSocksConnect = (Resolve-Path -LiteralPath $SocksConnectPath).Path
    $proxyCommand = "`"$resolvedSocksConnect`" $SocksProxyHost $SocksProxyPort %h %p"
    $args += @("-o", "ProxyCommand=$proxyCommand")
}

$args += $target

if ($ClearStaleRemote) {
    $clearArgs = @(
        "-o", "BatchMode=yes",
        "-o", "StrictHostKeyChecking=accept-new",
        "-o", "ConnectTimeout=8",
        "-p", $Pc2SshPort
    )
    if ($IdentityFile -ne "") {
        $clearArgs += @("-i", $IdentityFile)
    }
    if ($SocksProxyHost -ne "") {
        $clearArgs += @("-o", "ProxyCommand=$proxyCommand")
    }
    $remoteClearCommand = @'
sh -lc 'ss -lntp 2>/dev/null | sed -n "s/.*127[.]0[.]0[.]1:__PORT__.*pid=\([0-9][0-9]*\).*/\1/p" | sort -u | xargs -r kill 2>/dev/null || true'
'@
    $remoteClearCommand = $remoteClearCommand.Replace("__PORT__", [string]$Pc2TunnelPort).Trim()
    $clearArgs += @(
        $target,
        $remoteClearCommand
    )
    & $ssh.Source @clearArgs | Out-Null
    Start-Sleep -Milliseconds 500
}

Write-Host "Starting reverse tunnel: pc2 $Pc2TunnelHost`:$Pc2TunnelPort -> pc1 $Pc1SocksHost`:$Pc1SocksPort"
& $ssh.Source @args
