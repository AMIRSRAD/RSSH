#!/usr/bin/env bash
set -euo pipefail

echo "Stopping FileBrowser..."
systemctl disable --now filebrowser.service >/dev/null 2>&1 || true
rm -f /etc/systemd/system/filebrowser.service
systemctl daemon-reload

echo "Leaving data in place:"
echo "  /srv/files"
echo "  /etc/filebrowser"
echo
echo "To fully remove data later, run manually:"
echo "  rm -rf /srv/files /etc/filebrowser /var/lib/filebrowser"
echo "  userdel filebrowser"
