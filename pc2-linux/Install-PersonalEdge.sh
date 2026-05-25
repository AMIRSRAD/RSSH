#!/usr/bin/env bash
set -euo pipefail

PUBLIC_HOST="${1:-PC2_PUBLIC_IP_OR_HOST}"
PUBLIC_PORT="${2:-9444}"
TUNNEL_PORT="${3:-33080}"
SNI="${4:-www.google.com}"

SERVICE_NAME="personal-edge-xray"
BASE_DIR="/etc/personal-edge"
CONFIG_DIR="$BASE_DIR/xray"
CONFIG_PATH="$CONFIG_DIR/config.json"
LINK_PATH="$BASE_DIR/v2rayng-link.txt"

if [ "$(id -u)" -ne 0 ]; then
  echo "Run as root." >&2
  exit 1
fi

XRAY_BIN=""
for candidate in /usr/local/x-ui/bin/xray /usr/local/bin/xray /usr/bin/xray; do
  if [ -x "$candidate" ]; then
    XRAY_BIN="$candidate"
    break
  fi
done

if [ -z "$XRAY_BIN" ]; then
  if [ -f /tmp/personal-edge-xray ]; then
    install -m 0755 /tmp/personal-edge-xray /usr/local/bin/xray
    XRAY_BIN="/usr/local/bin/xray"
  else
    echo "Could not find xray binary. Expected /usr/local/x-ui/bin/xray, /usr/local/bin/xray, or /tmp/personal-edge-xray." >&2
    exit 1
  fi
fi

mkdir -p "$CONFIG_DIR"

UUID="$(cat /proc/sys/kernel/random/uuid)"
KEYS="$("$XRAY_BIN" x25519)"
PRIVATE_KEY="$(printf '%s\n' "$KEYS" | sed -n 's/^Private[Kk]ey: //p')"
PUBLIC_KEY="$(printf '%s\n' "$KEYS" | sed -n 's/^Public[Kk]ey: //p; s/^Password (PublicKey): //p')"
SHORT_ID="$(openssl rand -hex 8)"

if [ -z "$PRIVATE_KEY" ] || [ -z "$PUBLIC_KEY" ]; then
  echo "Could not parse xray x25519 keypair output:" >&2
  printf '%s\n' "$KEYS" >&2
  exit 1
fi

cat > "$CONFIG_PATH" <<EOF
{
  "log": {
    "loglevel": "warning"
  },
  "inbounds": [
    {
      "listen": "0.0.0.0",
      "port": $PUBLIC_PORT,
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "$UUID",
            "flow": "xtls-rprx-vision",
            "email": "personal"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "$SNI:443",
          "serverNames": [
            "$SNI"
          ],
          "privateKey": "$PRIVATE_KEY",
          "shortIds": [
            "$SHORT_ID"
          ]
        }
      },
      "tag": "personal-in"
    }
  ],
  "outbounds": [
    {
      "tag": "to-pc1-manual",
      "protocol": "socks",
      "settings": {
        "servers": [
          {
            "address": "127.0.0.1",
            "port": $TUNNEL_PORT
          }
        ]
      }
    },
    {
      "tag": "blocked",
      "protocol": "blackhole",
      "settings": {}
    }
  ],
  "policy": {
    "levels": {
      "0": {
        "connIdle": 60,
        "handshake": 8,
        "uplinkOnly": 2,
        "downlinkOnly": 5,
        "statsUserUplink": true,
        "statsUserDownlink": true,
        "bufferSize": 4
      }
    },
    "system": {
      "statsInboundUplink": true,
      "statsInboundDownlink": true,
      "statsOutboundUplink": true,
      "statsOutboundDownlink": true
    }
  },
  "routing": {
    "domainStrategy": "AsIs",
    "rules": [
      {
        "type": "field",
        "protocol": [
          "bittorrent"
        ],
        "outboundTag": "blocked"
      }
    ]
  }
}
EOF

"$XRAY_BIN" -test -config "$CONFIG_PATH"

cat > "/etc/systemd/system/$SERVICE_NAME.service" <<EOF
[Unit]
Description=Personal Edge Xray
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=$XRAY_BIN run -config $CONFIG_PATH
Restart=on-failure
RestartSec=5s
LimitNOFILE=4096

[Install]
WantedBy=multi-user.target
EOF

cat > "$LINK_PATH" <<EOF
vless://$UUID@$PUBLIC_HOST:$PUBLIC_PORT?type=tcp&security=reality&pbk=$PUBLIC_KEY&fp=chrome&sni=$SNI&sid=$SHORT_ID&flow=xtls-rprx-vision#personal-edge
EOF

systemctl daemon-reload
systemctl disable --now "$SERVICE_NAME.service" >/dev/null 2>&1 || true

if command -v ufw >/dev/null 2>&1 && ufw status | grep -qi active; then
  ufw allow "$PUBLIC_PORT/tcp" >/dev/null || true
fi

echo "Installed $SERVICE_NAME.service stopped/disabled by default."
echo "Config: $CONFIG_PATH"
echo "Client link: $LINK_PATH"
cat "$LINK_PATH"

