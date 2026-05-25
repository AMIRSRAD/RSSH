# PC2 FileBrowser Service

## Access

```text
http://PC2_PUBLIC_IP_OR_HOST/
https://PC2_PUBLIC_IP_OR_HOST:9443/
```

The HTTP root page is a static `Amir's File Portal` landing page that links to the file portal.

The certificate is self-signed, so browsers will show a certificate warning.

Admin credentials are stored locally on PC1:

```text
D:\Salar\Projects\RSSH\backups\filebrowser-credentials-*\filebrowser-admin.txt
```

## Active Layout

```text
Binary:        /usr/local/bin/filebrowser
Config/db:     /etc/filebrowser/
TLS cert/key:  /etc/filebrowser/tls/
Files root:    /srv/files
Service:       /etc/systemd/system/filebrowser.service
Landing page:  /var/www/letsencrypt/index.html
HTTP service:  /etc/systemd/system/acme-http.service
```

## Commands

```bash
systemctl status filebrowser --no-pager
systemctl restart filebrowser
ss -lntp | grep ':9443'
journalctl -u filebrowser -n 80 --no-pager
ls -la /srv/files
```

## Sharing

Use the admin account to upload/manage files. For public access, create explicit FileBrowser share links for selected files or folders.

Do not make the whole file tree anonymous unless you intentionally want public browsing.

## Bundle

Offline install bundle:

```text
D:\Salar\Projects\RSSH\dist\filebrowser-pc2-bundle
D:\Salar\Projects\RSSH\dist\filebrowser-pc2-bundle.zip
```

