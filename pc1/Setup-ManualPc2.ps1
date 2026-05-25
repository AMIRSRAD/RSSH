[CmdletBinding()]
param(
    [string]$Pc2Host = "PC2_PUBLIC_IP_OR_HOST",
    [string]$Pc2User = "root",
    [int]$Pc2SshPort = 9011,
    [string]$Password = $env:MANUAL_PC2_PASSWORD,
    [string]$IdentityFile = "$env:USERPROFILE\.ssh\pc1_manual_to_pc2_ed25519",
    [int]$PublicPort = 9444,
    [int]$TunnelPort = 33080,
    [string]$Sni = "www.google.com"
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$Installer = Join-Path $RepoRoot "pc2-linux\Install-PersonalEdge.sh"
$BundledXrayCandidates = @(
    (Join-Path $RepoRoot "pc2-linux\xray\xray"),
    (Join-Path $RepoRoot "dist\pc2-linux-bundle\xray\xray")
)
$BundledXray = $BundledXrayCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
$LinkOut = Join-Path $RepoRoot "config\manual-v2rayng-link.txt"

if (-not (Test-Path -LiteralPath $Installer)) {
    throw "Missing installer: $Installer"
}

if (-not $Password) {
    $secure = Read-Host "PC2 root password" -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { $Password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

$plink = (Get-Command plink.exe -ErrorAction Stop).Source
$pscp = (Get-Command pscp.exe -ErrorAction Stop).Source

$IdentityFile = [Environment]::ExpandEnvironmentVariables($IdentityFile)
$pub = "$IdentityFile.pub"
if (-not (Test-Path -LiteralPath $IdentityFile) -or -not (Test-Path -LiteralPath $pub)) {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $IdentityFile) | Out-Null
    $keygenCommand = 'ssh-keygen.exe -t ed25519 -N "" -f "' + $IdentityFile + '"'
    cmd.exe /c $keygenCommand
    if ($LASTEXITCODE -ne 0) { throw "ssh-keygen failed with exit code $LASTEXITCODE" }
}

$publicKey = (Get-Content -LiteralPath $pub -Raw).Trim()

Write-Host "Accepting PC2 host key for PuTTY/plink if needed..."
$null = "y" | & $plink -ssh -P $Pc2SshPort -l $Pc2User -pw $Password $Pc2Host "true" 2>$null

Write-Host "Installing PC1 manual public key on PC2..."
$escapedKey = $publicKey.Replace("'", "'\''")
$remoteKeyCmd = "mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && grep -qxF '$escapedKey' ~/.ssh/authorized_keys || printf '%s\n' '$escapedKey' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys"
& $plink -ssh -batch -P $Pc2SshPort -l $Pc2User -pw $Password $Pc2Host $remoteKeyCmd
if ($LASTEXITCODE -ne 0) { throw "Could not install public key on PC2" }

Write-Host "Uploading personal-edge installer..."
& $pscp -batch -P $Pc2SshPort -l $Pc2User -pw $Password $Installer "$Pc2Host`:/tmp/Install-PersonalEdge.sh"
if ($LASTEXITCODE -ne 0) { throw "Upload failed" }

if (Test-Path -LiteralPath $BundledXray) {
    Write-Host "Uploading bundled Linux Xray binary..."
    & $pscp -batch -P $Pc2SshPort -l $Pc2User -pw $Password $BundledXray "$Pc2Host`:/tmp/personal-edge-xray"
    if ($LASTEXITCODE -ne 0) { throw "Xray upload failed" }
}

Write-Host "Running PC2 personal-edge installer..."
& $plink -ssh -batch -P $Pc2SshPort -l $Pc2User -pw $Password $Pc2Host "bash /tmp/Install-PersonalEdge.sh '$Pc2Host' '$PublicPort' '$TunnelPort' '$Sni'"
if ($LASTEXITCODE -ne 0) { throw "PC2 installer failed" }

Write-Host "Fetching client link..."
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $LinkOut) | Out-Null
$link = & $plink -ssh -batch -P $Pc2SshPort -l $Pc2User -pw $Password $Pc2Host "cat /etc/personal-edge/v2rayng-link.txt"
if ($LASTEXITCODE -ne 0 -or -not $link) { throw "Could not fetch generated link" }
$link | Set-Content -LiteralPath $LinkOut -Encoding utf8

Write-Host "Manual PC2 setup complete."
Write-Host "Identity: $IdentityFile"
Write-Host "Link: $LinkOut"

