# PC2 Active Layout

PC2 no longer uses one obvious project folder. The active setup is installed into normal Linux system locations.

## Active Files

```text
3x-ui program:
  /usr/local/x-ui/

3x-ui database/config:
  /etc/x-ui/x-ui.db

Generated running Xray config:
  /usr/local/x-ui/bin/config.json

Custom watchdog:
  /usr/local/bin/edge-gateway-health

Watchdog systemd units:
  /etc/systemd/system/edge-gateway-health.service
  /etc/systemd/system/edge-gateway-health.timer

Watchdog state:
  /var/lib/edge-gateway/

Watchdog log:
  /var/log/edge-gateway-health.log

SSH config:
  /etc/ssh/sshd_config
  /etc/ssh/sshd_config.d/

SSH authorized keys:
  /root/.ssh/authorized_keys

FileBrowser program:
  /usr/local/bin/filebrowser

FileBrowser config/database:
  /etc/filebrowser/

FileBrowser shared files:
  /srv/files

FileBrowser systemd unit:
  /etc/systemd/system/filebrowser.service
```

## Useful PC2 Commands

```bash
systemctl status x-ui --no-pager
systemctl status edge-gateway-health.timer --no-pager
systemctl status filebrowser --no-pager
ls -la /usr/local/x-ui
ls -la /etc/x-ui
ls -la /usr/local/bin/edge-gateway-health
ls -la /etc/systemd/system/edge-gateway-health.*
ls -la /srv/files
ls -la /etc/filebrowser
tail -50 /var/log/edge-gateway-health.log
journalctl -u filebrowser -n 80 --no-pager
```

## Health Check

```bash
systemctl is-active x-ui
systemctl is-active edge-gateway-health.timer
systemctl is-active filebrowser
ss -lntp | grep -E ':443|:8443|:9011|:31080|:32080|:2053|:9443'
curl -fsS --proxy socks5h://127.0.0.1:31080 --max-time 15 https://www.gstatic.com/generate_204 -o /dev/null -w '31080=%{http_code}\n'
curl -fsS --proxy socks5h://127.0.0.1:32080 --max-time 15 https://www.gstatic.com/generate_204 -o /dev/null -w '32080=%{http_code}\n'
```

## Public File Sharing

FileBrowser is available at:

```text
https://PC2_PUBLIC_IP_OR_HOST:9443/
```

It uses a self-signed TLS certificate, so browsers will show a certificate warning.

Admin credentials are stored locally on PC1 under:

```text
D:\Salar\Projects\RSSH\backups\filebrowser-credentials-*\filebrowser-admin.txt
```

Public users should receive explicit FileBrowser share links only.

## Removed Old Locations

These were old setup or custom-management leftovers and are no longer active:

```text
/root/pc2-linux-bundle
/root/pc2-3xui-migration
/root/rssh_panel.py
/root/Manage-XrayUsers.sh
/usr/local/bin/rssh-panel
/usr/local/bin/rssh-users
/etc/rssh-panel.password
/etc/rssh-panel.secret
/etc/rssh-users.env
/usr/local/etc/xray/rssh-users.json
```

