# Manual Personal Mode

This mode is separate from the old always-on RSSH/3x-ui path.

## Ports

```text
PC2 SSH: PC2_PUBLIC_IP_OR_HOST:9011
PC2 personal VLESS REALITY: PC2_PUBLIC_IP_OR_HOST:9444
PC2 reverse SOCKS: 127.0.0.1:33080
PC1 v2rayN SOCKS: 127.0.0.1:10808
```

## PC2 Files

```text
/usr/local/bin/xray
/etc/personal-edge/xray/config.json
/etc/personal-edge/v2rayng-link.txt
/etc/systemd/system/personal-edge-xray.service
```

The service is installed but disabled/stopped by default.

## PC1 Files

```text
config/manual-pc1.ini
config/manual-v2rayng-link.txt
pc1/Open-ManualTunnel.ps1
pc1/Close-ManualTunnel.ps1
pc1/Setup-ManualPc2.ps1
build/Release/rssh-manual-pc1.exe
```

## Usage

1. Keep v2rayN running on PC1 with SOCKS on `127.0.0.1:10808`.
2. Run `rssh-manual-pc1.exe`.
3. Click **Open tunnel**.
4. Use the copied `personal-edge` v2rayNG link.
5. Click **Close tunnel** when done.

Closed state means:

```text
personal-edge-xray.service = inactive
PC2 :9444 = closed
PC2 127.0.0.1:33080 = closed
PC1 has no ssh.exe process with -R 127.0.0.1:33080
```

## Checks

```powershell
ssh -i "$env:USERPROFILE\.ssh\pc1_manual_to_pc2_ed25519" -p 9011 root@PC2_PUBLIC_IP_OR_HOST "systemctl is-active personal-edge-xray.service; ss -lntp | grep -E ':9444|:33080' || true"
```

```powershell
Get-CimInstance Win32_Process | Where-Object {
    $_.Name -eq 'ssh.exe' -and $_.CommandLine -like '*33080*'
} | Select-Object ProcessId,CommandLine
```

