#!/usr/bin/env bash
set -euo pipefail

BUNDLE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="/usr/local/share/xray"
BIN_PATH="/usr/local/bin/xray"
CONFIG_DIR="/usr/local/etc/xray"
CONFIG_PATH="$CONFIG_DIR/config.json"
SERVICE_PATH="/etc/systemd/system/xray.service"
USER_PRUNE_SERVICE_PATH="/etc/systemd/system/rssh-users-prune.service"
USER_PRUNE_TIMER_PATH="/etc/systemd/system/rssh-users-prune.timer"
USAGE_SERVICE_PATH="/etc/systemd/system/rssh-usage-snapshot.service"
USAGE_TIMER_PATH="/etc/systemd/system/rssh-usage-snapshot.timer"
LIMIT_SERVICE_PATH="/etc/systemd/system/rssh-limit-enforcer.service"
LIMIT_TIMER_PATH="/etc/systemd/system/rssh-limit-enforcer.timer"
PANEL_SERVICE_PATH="/etc/systemd/system/rssh-panel.service"
PUBLIC_PORT="${PUBLIC_PORT:-443}"
SSH_PORT="${SSH_PORT:-22}"
TUNNEL_PORT="${TUNNEL_PORT:-31080}"
PUBLIC_HOST="${PUBLIC_HOST:-}"
PC1_KEY_PATH="$BUNDLE_DIR/pc1-public-key.pub"
LINKS_PATH="$BUNDLE_DIR/generated/v2rayng-links.txt"
SSHD_BIN=""

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

require_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    echo "Run as root: sudo ./Run-Pc2LinuxSetup.sh"
    exit 1
  fi
}

prompt_public_host() {
  if [[ -n "$PUBLIC_HOST" && "$PUBLIC_HOST" != "PC2_PUBLIC_IP" ]]; then
    return
  fi
  read -r -p "Enter this VPS public IP/host for client links: " PUBLIC_HOST
  if [[ -z "$PUBLIC_HOST" ]]; then
    echo "Public host is required."
    exit 1
  fi
}

prompt_pc1_key() {
  if [[ -s "$PC1_KEY_PATH" ]] && grep -Eq '^(ssh-ed25519|ssh-rsa) ' "$PC1_KEY_PATH"; then
    return
  fi
  echo "Paste PC1 public SSH key, then press Enter."
  echo "On PC1 use: Copy PC1 public key"
  read -r PC1_PUBLIC_KEY
  if [[ ! "$PC1_PUBLIC_KEY" =~ ^(ssh-ed25519|ssh-rsa)[[:space:]] ]]; then
    echo "Invalid SSH public key."
    exit 1
  fi
  printf '%s\n' "$PC1_PUBLIC_KEY" > "$PC1_KEY_PATH"
}

install_pc1_key() {
  local target_user="${SUDO_USER:-$USER}"
  local target_home
  target_home="$(getent passwd "$target_user" | cut -d: -f6)"
  if [[ -z "$target_home" || ! -d "$target_home" ]]; then
    target_home="/root"
    target_user="root"
  fi

  install -d -m 700 -o "$target_user" -g "$target_user" "$target_home/.ssh"
  touch "$target_home/.ssh/authorized_keys"
  chown "$target_user:$target_user" "$target_home/.ssh/authorized_keys"
  chmod 600 "$target_home/.ssh/authorized_keys"

  if ! grep -Fqx "$(cat "$PC1_KEY_PATH")" "$target_home/.ssh/authorized_keys"; then
    cat "$PC1_KEY_PATH" >> "$target_home/.ssh/authorized_keys"
  fi

  log "Installed PC1 public key for user $target_user"
}

configure_sshd() {
  if command -v sshd >/dev/null 2>&1; then
    SSHD_BIN="$(command -v sshd)"
  elif [[ -x /usr/sbin/sshd ]]; then
    SSHD_BIN="/usr/sbin/sshd"
  elif [[ -x /sbin/sshd ]]; then
    SSHD_BIN="/sbin/sshd"
  else
    echo "sshd is not installed. This offline bundle assumes the VPS image already includes OpenSSH Server."
    echo "Install openssh-server on the VPS image first, then rerun this script."
    exit 1
  fi

  install -d -m 755 /etc/ssh/sshd_config.d
  cat >/etc/ssh/sshd_config.d/99-rssh.conf <<EOF
AllowTcpForwarding yes
GatewayPorts no
PubkeyAuthentication yes
EOF

  if "$SSHD_BIN" -t; then
    systemctl restart ssh || systemctl restart sshd || true
  else
    echo "sshd configuration test failed."
    exit 1
  fi

  log "Configured sshd reverse forwarding"
}

install_xray() {
  if [[ ! -x "$BUNDLE_DIR/xray/xray" ]]; then
    echo "Missing bundled Linux Xray binary: $BUNDLE_DIR/xray/xray"
    exit 1
  fi
  if [[ ! -f "$BUNDLE_DIR/generated/config.json" ]]; then
    echo "Missing generated Xray config: $BUNDLE_DIR/generated/config.json"
    exit 1
  fi

  install -d -m 755 "$INSTALL_DIR" "$CONFIG_DIR"
  install -m 755 "$BUNDLE_DIR/xray/xray" "$BIN_PATH"
  cp -f "$BUNDLE_DIR/xray/geoip.dat" "$INSTALL_DIR/" 2>/dev/null || true
  cp -f "$BUNDLE_DIR/xray/geosite.dat" "$INSTALL_DIR/" 2>/dev/null || true
  cp -f "$BUNDLE_DIR/generated/config.json" "$CONFIG_PATH"
  chmod 644 "$CONFIG_PATH"
  if [[ -f "$BUNDLE_DIR/generated/reality-and-users.txt" ]]; then
    cp -f "$BUNDLE_DIR/generated/reality-and-users.txt" "$CONFIG_DIR/reality-and-users.txt"
    chmod 600 "$CONFIG_DIR/reality-and-users.txt"
  fi
  if [[ -f "$BUNDLE_DIR/Manage-XrayUsers.sh" ]]; then
    install -m 755 "$BUNDLE_DIR/Manage-XrayUsers.sh" /usr/local/bin/rssh-users
  fi
  if [[ -f "$BUNDLE_DIR/rssh_panel.py" ]]; then
    install -m 755 "$BUNDLE_DIR/rssh_panel.py" /usr/local/bin/rssh-panel
  fi

  "$BIN_PATH" -test -config "$CONFIG_PATH"

  cat >"$SERVICE_PATH" <<EOF
[Unit]
Description=Xray Core RSSH PC2
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=$BIN_PATH run -config $CONFIG_PATH
Restart=always
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable --now xray.service
  log "Installed and started xray.service"
}

install_user_prune_timer() {
  if [[ ! -x /usr/local/bin/rssh-users ]]; then
    return
  fi

  cat >"$USER_PRUNE_SERVICE_PATH" <<EOF
[Unit]
Description=Prune expired RSSH Xray users

[Service]
Type=oneshot
ExecStart=/usr/local/bin/rssh-users prune
EOF

  cat >"$USER_PRUNE_TIMER_PATH" <<EOF
[Unit]
Description=Run RSSH user expiry prune every 5 minutes

[Timer]
OnBootSec=2min
OnUnitActiveSec=5min
AccuracySec=30s
Persistent=true

[Install]
WantedBy=timers.target
EOF

  systemctl daemon-reload
  systemctl enable --now rssh-users-prune.timer
  log "Installed user expiry prune timer"
}

install_usage_timer() {
  if [[ ! -x /usr/local/bin/rssh-users ]]; then
    return
  fi

  cat >"$USAGE_SERVICE_PATH" <<EOF
[Unit]
Description=Snapshot RSSH Xray usage counters

[Service]
Type=oneshot
ExecStart=/usr/local/bin/rssh-users snapshot-usage
EOF

  cat >"$USAGE_TIMER_PATH" <<EOF
[Unit]
Description=Snapshot RSSH user usage every minute

[Timer]
OnBootSec=90s
OnUnitActiveSec=5min
AccuracySec=10s
Persistent=true

[Install]
WantedBy=timers.target
EOF

  systemctl daemon-reload
  systemctl enable --now rssh-usage-snapshot.timer
  log "Installed usage snapshot timer"
}

install_limit_timer() {
  if [[ ! -x /usr/local/bin/rssh-users ]]; then
    return
  fi

  cat >"$LIMIT_SERVICE_PATH" <<EOF
[Unit]
Description=Enforce RSSH user online session limits

[Service]
Type=oneshot
ExecStart=/usr/local/bin/rssh-users enforce-limits
EOF

  cat >"$LIMIT_TIMER_PATH" <<EOF
[Unit]
Description=Enforce RSSH online session limits every minute

[Timer]
OnBootSec=2min
OnUnitActiveSec=5min
AccuracySec=10s
Persistent=true

[Install]
WantedBy=timers.target
EOF

  systemctl daemon-reload
  systemctl enable --now rssh-limit-enforcer.timer
  log "Installed online session limit enforcer timer"
}

install_panel_service() {
  if [[ ! -x /usr/local/bin/rssh-panel ]]; then
    return
  fi

  cat >/etc/rssh-users.env <<EOF
PUBLIC_HOST=$PUBLIC_HOST
EOF
  chmod 600 /etc/rssh-users.env

  if [[ ! -f /etc/rssh-panel.password ]]; then
    python3 - <<'PY' >/etc/rssh-panel.password
import secrets
print(secrets.token_urlsafe(14))
PY
    chmod 600 /etc/rssh-panel.password
  fi

  cat >"$PANEL_SERVICE_PATH" <<EOF
[Unit]
Description=RSSH local management panel
After=network.target xray.service

[Service]
Type=simple
User=root
Environment=RSSH_PANEL_HOST=127.0.0.1
Environment=RSSH_PANEL_PORT=8080
ExecStart=/usr/local/bin/rssh-panel
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable --now rssh-panel.service
  log "Installed local panel at 127.0.0.1:8080"
  echo "Panel password:"
  cat /etc/rssh-panel.password
}

open_firewall() {
  if command -v ufw >/dev/null 2>&1; then
    ufw allow "${PUBLIC_PORT}/tcp" || true
    ufw allow "${SSH_PORT}/tcp" || true
    log "Updated ufw rules"
  elif command -v firewall-cmd >/dev/null 2>&1; then
    firewall-cmd --permanent --add-port="${PUBLIC_PORT}/tcp" || true
    firewall-cmd --permanent --add-port="${SSH_PORT}/tcp" || true
    firewall-cmd --reload || true
    log "Updated firewalld rules"
  else
    log "No ufw/firewalld detected; make sure TCP $PUBLIC_PORT and SSH TCP $SSH_PORT are allowed by provider firewall"
  fi
}

rewrite_client_link() {
  if [[ -f "$LINKS_PATH" ]]; then
    sed -i -E "s#@[^:/?]+:[0-9]+#@${PUBLIC_HOST}:${PUBLIC_PORT}#g" "$LINKS_PATH"
    log "Updated client link host to ${PUBLIC_HOST}:${PUBLIC_PORT}"
  fi
}

main() {
  require_root
  prompt_public_host
  prompt_pc1_key
  install_pc1_key
  configure_sshd
  install_xray
  install_user_prune_timer
  install_usage_timer
  install_limit_timer
  install_panel_service
  open_firewall
  rewrite_client_link

  echo
  echo "Linux PC2 setup complete."
  echo "Client links:"
  echo "$LINKS_PATH"
  echo
  echo "Next on PC1, set pc2 host/user/ssh_port and start the reverse tunnel."
  echo "Then test on this VPS:"
  echo "curl --proxy socks5h://127.0.0.1:${TUNNEL_PORT} https://ifconfig.me"
  echo
  echo "Panel from PC1:"
  echo "ssh -L 8080:127.0.0.1:8080 -p ${SSH_PORT} root@${PUBLIC_HOST}"
  echo "Open http://127.0.0.1:8080"
}

main "$@"
