[CmdletBinding()]
param(
    [string]$SocksHost = "127.0.0.1",
    [int]$SocksPort = 10808,
    [string]$Url = "https://ifconfig.me",
    [switch]$SkipRevocationCheck
)

$ErrorActionPreference = "Stop"

$proxy = "socks5h://$SocksHost`:$SocksPort"
Write-Host "Testing pc1 SOCKS proxy: $proxy"
$args = @("--proxy", $proxy)
if ($SkipRevocationCheck) {
    $args += "--ssl-no-revoke"
}
$args += $Url
curl.exe @args
