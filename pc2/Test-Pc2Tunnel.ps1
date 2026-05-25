[CmdletBinding()]
param(
    [string]$TunnelHost = "127.0.0.1",
    [int]$TunnelPort = 31080,
    [string]$Url = "https://ifconfig.me"
)

$ErrorActionPreference = "Stop"

$proxy = "socks5h://$TunnelHost`:$TunnelPort"
Write-Host "Testing pc2 -> reverse tunnel -> pc1 SOCKS path: $proxy"
curl.exe --proxy $proxy $Url
