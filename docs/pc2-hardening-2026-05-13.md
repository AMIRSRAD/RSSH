# PC2 Hardening Notes - 2026-05-13

## Backup

Full working backup was created before cleanup/hardening.

Local backup files:

```text
D:\Salar\Projects\RSSH\backups\pc2-full-working-backup-20260513-084210.tar.gz
D:\Salar\Projects\RSSH\backups\pc2-full-working-backup-20260513-084210.tar.gz.sha256
D:\Salar\Projects\RSSH\backups\pc2-full-working-backup-20260513-084210-manifest.txt
D:\Salar\Projects\RSSH\backups\pc2-full-working-backup-20260513-084210.tar.gz.enc
D:\Salar\Projects\RSSH\backups\pc2-full-working-backup-20260513-084210.tar.gz.enc.sha256
D:\Salar\Projects\RSSH\backups\pc2-backup-encryption-passphrase-20260513-084210.txt
```

Remote encrypted backup files:

```text
/root/pc2-full-working-backup-20260513-084210.tar.gz.enc
/root/pc2-full-working-backup-20260513-084210.tar.gz.enc.sha256
/root/pc2-full-working-backup-20260513-084210-manifest.txt
```

## Current Public Services

```text
SSH:              PC2_PUBLIC_IP_OR_HOST:9011
3x-ui/Xray A:     PC2_PUBLIC_IP_OR_HOST:443
3x-ui/Xray B:     PC2_PUBLIC_IP_OR_HOST:8443
3x-ui panel:      127.0.0.1:2053 only
PC1-1 tunnel:     127.0.0.1:31080
PC1-2 tunnel:     127.0.0.1:32080
```

Panel URL through SSH tunnel:

```text
http://127.0.0.1:2053/edge-fdd87f2f261c2aecc51c2a/
```

## Completed Changes

- Removed old custom RSSH management files from PC2 after backup.
- Disabled and removed old custom `rssh-*` systemd units.
- Removed old `/usr/local/bin/rssh-panel` and `/usr/local/bin/rssh-users`.
- Renamed the 3x-ui panel base path from `/rssh-.../` to `/edge-.../`.
- Renamed the active custom health watchdog to:

```text
edge-gateway-health.service
edge-gateway-health.timer
/usr/local/bin/edge-gateway-health
/var/log/edge-gateway-health.log
/var/lib/edge-gateway/health.failcount
```

- SSH password login is disabled.
- Root SSH remains key-only on port `9011`.
- Xray has no direct `freedom` outbound fallback.

## Naming Rule

Use neutral operational names for our own helper code:

```text
edge-gateway
edge-gateway-health
access-gateway
relay-agent
gateway-watch
```

Avoid impersonating real system components such as:

```text
systemd-networkd
dbus
cron
auditd
cloud-init
kernel
```

Reason: fake system names make maintenance dangerous and can break future troubleshooting. Neutral names reduce obvious project fingerprints without pretending to be OS internals.

## Verification Commands

```bash
systemctl is-active x-ui edge-gateway-health.timer
ss -lntp | grep -E ':443|:8443|:9011|:31080|:32080|:2053'
/usr/local/x-ui/bin/xray-linux-amd64 -test -config /usr/local/x-ui/bin/config.json
curl -fsS --proxy socks5h://127.0.0.1:31080 --max-time 15 https://www.gstatic.com/generate_204 -o /dev/null -w '31080=%{http_code}\n'
curl -fsS --proxy socks5h://127.0.0.1:32080 --max-time 15 https://www.gstatic.com/generate_204 -o /dev/null -w '32080=%{http_code}\n'
sshd -T | grep -E '^(port|permitrootlogin|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication)'
```

