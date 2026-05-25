[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ServerHost,

    [int]$PublicPort = 443,
    [int]$TunnelPort = 31080,
    [string]$TunnelHost = "127.0.0.1",
    [string]$RealityDest = "www.microsoft.com:443",
    [string[]]$ServerNames = @("www.microsoft.com"),
    [int]$UserCount = 1,
    [string]$RemarkPrefix = "pc1-egress",
    [string]$OutputDir = (Join-Path $PSScriptRoot "generated"),
    [string]$XrayExe = "xray.exe",
    [string]$ToolsDir = (Join-Path $PSScriptRoot "tools"),
    [string]$DownloadUrl = "https://github.com/XTLS/Xray-core/releases/latest/download/Xray-windows-64.zip"
)

$ErrorActionPreference = "Stop"

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$Value
    )

    $encoding = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($Path, $Value, $encoding)
}

function Resolve-Xray {
    param([string]$PathOrCommand)

    if (Test-Path -LiteralPath $PathOrCommand) {
        return (Resolve-Path -LiteralPath $PathOrCommand).Path
    }

    $command = Get-Command $PathOrCommand -ErrorAction SilentlyContinue
    if ($null -ne $command) {
        return $command.Source
    }

    New-Item -ItemType Directory -Force -Path $ToolsDir | Out-Null
    $downloadedXray = Join-Path $ToolsDir "xray.exe"
    if (Test-Path -LiteralPath $downloadedXray) {
        return $downloadedXray
    }

    $zipPath = Join-Path $env:TEMP "xray-windows-64.zip"
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Write-Host "xray.exe was not found. Downloading Xray from $DownloadUrl"
    Invoke-WebRequest -UseBasicParsing -Uri $DownloadUrl -OutFile $zipPath
    Expand-Archive -LiteralPath $zipPath -DestinationPath $ToolsDir -Force

    if (-not (Test-Path -LiteralPath $downloadedXray)) {
        throw "xray.exe was not found after download in $ToolsDir"
    }

    return $downloadedXray
}

function New-ShortId {
    $bytes = [byte[]]::new(8)
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
    } finally {
        $rng.Dispose()
    }

    return (($bytes | ForEach-Object { $_.ToString("x2") }) -join "")
}

$resolvedXray = Resolve-Xray -PathOrCommand $XrayExe
$keyOutput = & $resolvedXray x25519 2>&1
if ($LASTEXITCODE -ne 0) {
    throw "xray x25519 failed: $keyOutput"
}

$privateMatch = $keyOutput | Select-String -Pattern "Private\s*key:\s*(.+)|PrivateKey:\s*(.+)"
$publicMatch = $keyOutput | Select-String -Pattern "Public\s*key:\s*(.+)|Password\s*\(PublicKey\):\s*(.+)|PublicKey:\s*(.+)"

if ($null -eq $privateMatch -or $null -eq $publicMatch) {
    throw "Could not parse REALITY keypair from xray output: $keyOutput"
}

$privateGroups = $privateMatch.Matches[0].Groups | Where-Object { $_.Success -and $_.Value -notmatch "Private" }
$publicGroups = $publicMatch.Matches[0].Groups | Where-Object { $_.Success -and $_.Value -notmatch "Public|Password" }

$privateKey = $privateGroups[-1].Value.Trim()
$publicKey = $publicGroups[-1].Value.Trim()
if ($privateKey -eq "" -or $publicKey -eq "") {
    throw "Could not parse REALITY keypair from xray output: $keyOutput"
}

$shortId = New-ShortId
$users = for ($i = 1; $i -le $UserCount; $i++) {
    $uuid = [guid]::NewGuid().ToString()
    [pscustomobject]@{
        id = $uuid
        flow = "xtls-rprx-vision"
        email = "user$i@$RemarkPrefix"
    }
}

$config = [ordered]@{
    log = [ordered]@{
        loglevel = "warning"
    }
    inbounds = @(
        [ordered]@{
            tag = "vless-reality-in"
            listen = "0.0.0.0"
            port = $PublicPort
            protocol = "vless"
            settings = [ordered]@{
                clients = @($users)
                decryption = "none"
            }
            streamSettings = [ordered]@{
                network = "tcp"
                security = "reality"
                realitySettings = [ordered]@{
                    show = $false
                    dest = $RealityDest
                    serverNames = $ServerNames
                    privateKey = $privateKey
                    shortIds = @($shortId)
                }
            }
            sniffing = [ordered]@{
                enabled = $true
                destOverride = @("http", "tls", "quic")
            }
        }
    )
    outbounds = @(
        [ordered]@{
            tag = "to-pc1"
            protocol = "socks"
            settings = [ordered]@{
                servers = @(
                    [ordered]@{
                        address = $TunnelHost
                        port = $TunnelPort
                    }
                )
            }
        }
    )
}

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

$configPath = Join-Path $OutputDir "config.json"
$linksPath = Join-Path $OutputDir "v2rayng-links.txt"
$secretsPath = Join-Path $OutputDir "reality-and-users.txt"

Write-Utf8NoBom -Path $configPath -Value ($config | ConvertTo-Json -Depth 20)

$links = foreach ($user in $users) {
    $remark = [uri]::EscapeDataString("$RemarkPrefix-$($user.email.Split('@')[0])")
    $query = "type=tcp&security=reality&pbk=$([uri]::EscapeDataString($publicKey))&fp=chrome&sni=$([uri]::EscapeDataString($ServerNames[0]))&sid=$shortId&flow=xtls-rprx-vision"
    "vless://$($user.id)@$ServerHost`:$PublicPort`?$query#$remark"
}

Write-Utf8NoBom -Path $linksPath -Value (($links -join [Environment]::NewLine) + [Environment]::NewLine)

$secretLines = @(
    "REALITY private key: $privateKey",
    "REALITY public key:  $publicKey",
    "REALITY short ID:    $shortId",
    "",
    "Users:"
) + @($users | ForEach-Object { "$($_.email) $($_.id)" })

Write-Utf8NoBom -Path $secretsPath -Value (($secretLines -join [Environment]::NewLine) + [Environment]::NewLine)

Write-Host "Wrote Xray config: $configPath"
Write-Host "Wrote v2rayNG links: $linksPath"
Write-Host "Wrote key/user details: $secretsPath"
