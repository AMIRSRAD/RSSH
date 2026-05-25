# PC2 FileBrowser Bundle

This bundle installs a public FileBrowser service on PC2 without changing the existing VPN/3x-ui ports.

## Defaults

```text
URL: https://PC2_PUBLIC_IP_OR_HOST:9443/
Binary: /usr/local/bin/filebrowser
Config/database: /etc/filebrowser/
Files root: /srv/files
Service: filebrowser.service
TLS: self-signed certificate
```

## Install

Copy this folder to PC2, then run:

```bash
cd /root/filebrowser-pc2-bundle
sudo bash Install-FileBrowser.sh
```

The installer asks for the admin username/password unless `ADMIN_USER` and `ADMIN_PASSWORD` are provided in the environment.

Example non-interactive install:

```bash
sudo ADMIN_USER=admin ADMIN_PASSWORD='CHANGE_ME' bash Install-FileBrowser.sh
```

## Open

Open:

```text
https://PC2_PUBLIC_IP_OR_HOST:9443/
```

Accept the self-signed certificate warning in the browser.

## Sharing Model

Use the admin account to upload/manage files. Public users should receive explicit FileBrowser share links only.

## Check

```bash
systemctl status filebrowser --no-pager
ss -lntp | grep ':9443'
journalctl -u filebrowser -n 80 --no-pager
```

## Rollback

```bash
sudo bash Rollback-FileBrowser.sh
```

Rollback stops and removes the service but leaves `/srv/files` and `/etc/filebrowser` in place.

