#!/usr/bin/env bash
set -euo pipefail

TUNNEL_PORT="${1:-31080}"

echo "Checking local SOCKS tunnel on 127.0.0.1:${TUNNEL_PORT}"
curl --proxy "socks5h://127.0.0.1:${TUNNEL_PORT}" --max-time 12 https://ifconfig.me
echo
