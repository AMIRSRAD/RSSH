#!/usr/bin/env bash
set -euo pipefail

BUNDLE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ARCHIVE="$BUNDLE_DIR/linux-amd64-filebrowser.tar.gz"
INSTALL_BIN="/usr/local/bin/filebrowser"
CONFIG_DIR="/etc/filebrowser"
DB_PATH="$CONFIG_DIR/filebrowser.db"
TLS_DIR="$CONFIG_DIR/tls"
CERT_PATH="$TLS_DIR/filebrowser.crt"
KEY_PATH="$TLS_DIR/filebrowser.key"
ROOT_DIR="/srv/files"
SERVICE_PATH="/etc/systemd/system/filebrowser.service"
PUBLIC_HOST="${PUBLIC_HOST:-PC2_PUBLIC_IP_OR_HOST}"
PUBLIC_PORT="${PUBLIC_PORT:-9443}"
ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-}"

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

require_root() {
  if [[ "$(id -u)" -ne 0 ]]; then
    echo "Run as root." >&2
    exit 1
  fi
}

read_password_if_needed() {
  if [[ -n "$ADMIN_PASSWORD" ]]; then
    return
  fi
  printf 'FileBrowser admin username [%s]: ' "$ADMIN_USER"
  read -r input_user
  if [[ -n "$input_user" ]]; then
    ADMIN_USER="$input_user"
  fi
  while [[ -z "$ADMIN_PASSWORD" ]]; do
    printf 'FileBrowser admin password: '
    read -r -s ADMIN_PASSWORD
    printf '\n'
    if [[ -z "$ADMIN_PASSWORD" ]]; then
      echo "Password cannot be empty."
    fi
  done
}

backup_existing() {
  local stamp
  stamp="$(date +%Y%m%d-%H%M%S)"
  if [[ -x "$INSTALL_BIN" || -d "$CONFIG_DIR" || -f "$SERVICE_PATH" ]]; then
    local backup="/root/filebrowser-preinstall-$stamp.tar.gz"
    log "Backing up existing FileBrowser state to $backup"
    tar -czf "$backup" \
      "$INSTALL_BIN" \
      "$CONFIG_DIR" \
      "$SERVICE_PATH" \
      2>/dev/null || true
  fi
}

install_binary() {
  if [[ ! -f "$ARCHIVE" ]]; then
    echo "Missing bundled FileBrowser archive: $ARCHIVE" >&2
    exit 1
  fi
  local tmp
  tmp="$(mktemp -d)"
  tar -xzf "$ARCHIVE" -C "$tmp"
  if [[ ! -x "$tmp/filebrowser" ]]; then
    echo "Archive did not contain executable filebrowser binary." >&2
    exit 1
  fi
  install -m 0755 "$tmp/filebrowser" "$INSTALL_BIN"
  rm -rf "$tmp"
  log "Installed $INSTALL_BIN"
}

create_user_and_dirs() {
  if ! id filebrowser >/dev/null 2>&1; then
    useradd --system --home-dir /var/lib/filebrowser --shell /usr/sbin/nologin filebrowser
  fi
  mkdir -p "$CONFIG_DIR" "$TLS_DIR" "$ROOT_DIR" /var/lib/filebrowser
  chown -R filebrowser:filebrowser "$CONFIG_DIR" "$ROOT_DIR" /var/lib/filebrowser
  chmod 0750 "$CONFIG_DIR" "$TLS_DIR"
  chmod 0755 "$ROOT_DIR"
}

create_tls() {
  if [[ -f "$CERT_PATH" && -f "$KEY_PATH" ]]; then
    log "TLS certificate already exists"
    return
  fi
  if ! command -v openssl >/dev/null 2>&1; then
    echo "openssl is required to create the self-signed certificate." >&2
    exit 1
  fi
  openssl req -x509 -newkey rsa:2048 -sha256 -days 825 -nodes \
    -keyout "$KEY_PATH" \
    -out "$CERT_PATH" \
    -subj "/CN=$PUBLIC_HOST" \
    -addext "subjectAltName=IP:$PUBLIC_HOST,DNS:localhost" >/dev/null 2>&1
  chown filebrowser:filebrowser "$CERT_PATH" "$KEY_PATH"
  chmod 0640 "$KEY_PATH"
  chmod 0644 "$CERT_PATH"
  log "Created self-signed TLS certificate for $PUBLIC_HOST"
}

configure_filebrowser() {
  rm -f "$DB_PATH"
  sudo -u filebrowser "$INSTALL_BIN" -d "$DB_PATH" config init
  sudo -u filebrowser "$INSTALL_BIN" -d "$DB_PATH" config set \
    --address 0.0.0.0 \
    --port "$PUBLIC_PORT" \
    --root "$ROOT_DIR" \
    --cert "$CERT_PATH" \
    --key "$KEY_PATH" \
    --branding.name "File Share"
  sudo -u filebrowser "$INSTALL_BIN" -d "$DB_PATH" users add "$ADMIN_USER" "$ADMIN_PASSWORD" --perm.admin
  log "Configured FileBrowser database"
}

install_service() {
  cat >"$SERVICE_PATH" <<EOF
[Unit]
Description=FileBrowser file sharing service
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=filebrowser
Group=filebrowser
WorkingDirectory=$ROOT_DIR
ExecStart=$INSTALL_BIN -d $DB_PATH
Restart=on-failure
RestartSec=5s
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true
ReadWritePaths=$ROOT_DIR $CONFIG_DIR /var/lib/filebrowser

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now filebrowser.service
  log "Installed and started filebrowser.service"
}

open_firewall_if_present() {
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi active; then
    ufw allow "$PUBLIC_PORT/tcp"
    log "Opened ufw TCP $PUBLIC_PORT"
  elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then
    firewall-cmd --permanent --add-port="$PUBLIC_PORT/tcp"
    firewall-cmd --reload
    log "Opened firewalld TCP $PUBLIC_PORT"
  else
    log "No active ufw/firewalld detected; ensure provider firewall allows TCP $PUBLIC_PORT"
  fi
}

write_info() {
  cat >"$CONFIG_DIR/admin-info.txt" <<EOF
URL=https://$PUBLIC_HOST:$PUBLIC_PORT/
ADMIN_USER=$ADMIN_USER
ROOT_DIR=$ROOT_DIR
NOTE=Admin password was supplied during setup and is not written here.
EOF
  chown root:root "$CONFIG_DIR/admin-info.txt"
  chmod 0600 "$CONFIG_DIR/admin-info.txt"
}

main() {
  require_root
  read_password_if_needed
  backup_existing
  install_binary
  create_user_and_dirs
  create_tls
  configure_filebrowser
  install_service
  open_firewall_if_present
  write_info
  log "FileBrowser ready: https://$PUBLIC_HOST:$PUBLIC_PORT/"
}

main "$@"

