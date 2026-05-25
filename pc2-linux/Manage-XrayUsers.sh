#!/usr/bin/env bash
set -euo pipefail

CONFIG_PATH="${CONFIG_PATH:-/usr/local/etc/xray/config.json}"
STATE_PATH="${STATE_PATH:-/usr/local/etc/xray/rssh-users.json}"
LINKS_PATH="${LINKS_PATH:-/usr/local/etc/xray/v2rayng-links.txt}"
SECRETS_PATH="${SECRETS_PATH:-}"
SERVICE_NAME="${SERVICE_NAME:-xray}"
ENV_PATH="${ENV_PATH:-/etc/rssh-users.env}"

if [[ -f "$ENV_PATH" ]]; then
  # shellcheck disable=SC1090
  source "$ENV_PATH"
fi

usage() {
  cat <<'EOF'
Usage:
  sudo ./Manage-XrayUsers.sh add <name> <hours> [public-host]
  sudo ./Manage-XrayUsers.sh remove <name-or-uuid>
  sudo ./Manage-XrayUsers.sh list
  sudo ./Manage-XrayUsers.sh link <name-or-uuid> [public-host]
  sudo ./Manage-XrayUsers.sh prune
  sudo ./Manage-XrayUsers.sh doctor
  sudo ./Manage-XrayUsers.sh enforce-limits
  sudo ./Manage-XrayUsers.sh snapshot-usage
  sudo ./Manage-XrayUsers.sh set-quota-gb <name-or-uuid> <gb>
  sudo ./Manage-XrayUsers.sh set-max-online <name-or-uuid> <count>
  sudo ./Manage-XrayUsers.sh set-host <public-host>

Examples:
  sudo ./Manage-XrayUsers.sh add ali 24 PC2_PUBLIC_IP_OR_HOST
  sudo ./Manage-XrayUsers.sh set-host PC2_PUBLIC_IP_OR_HOST
  sudo ./Manage-XrayUsers.sh add test 2
  sudo ./Manage-XrayUsers.sh list
  sudo ./Manage-XrayUsers.sh remove ali

PUBLIC_HOST can also be set as an environment variable:
  sudo PUBLIC_HOST=PC2_PUBLIC_IP_OR_HOST ./Manage-XrayUsers.sh add ali 24
EOF
}

need_root_for_write() {
  case "${1:-}" in
    add|remove|prune|set-host|snapshot-usage|set-max-online|set-quota-gb|enforce-limits)
    if [[ "${EUID}" -ne 0 ]]; then
        echo "This command writes Xray config. Run with sudo."
        exit 1
      fi
      ;;
  esac
}

backup_path() {
  local path="$1"
  if [[ -f "$path" ]]; then
    cp -f "$path" "$path.rssh-bak"
  fi
}

restore_path() {
  local path="$1"
  if [[ -f "$path.rssh-bak" ]]; then
    cp -f "$path.rssh-bak" "$path"
  fi
}

clear_backup() {
  local path="$1"
  rm -f "$path.rssh-bak"
}

find_secrets_path() {
  if [[ -n "$SECRETS_PATH" && -f "$SECRETS_PATH" ]]; then
    printf '%s\n' "$SECRETS_PATH"
    return
  fi

  local candidates=(
    "/usr/local/etc/xray/reality-and-users.txt"
    "$(pwd)/generated/reality-and-users.txt"
    "$(dirname "$0")/generated/reality-and-users.txt"
  )

  local path
  for path in "${candidates[@]}"; do
    if [[ -f "$path" ]]; then
      printf '%s\n' "$path"
      return
    fi
  done
}

run_python() {
  local command="$1"
  shift || true
  local secrets
  secrets="$(find_secrets_path || true)"

  RSSH_COMMAND="$command" \
  RSSH_CONFIG_PATH="$CONFIG_PATH" \
  RSSH_STATE_PATH="$STATE_PATH" \
  RSSH_LINKS_PATH="$LINKS_PATH" \
  RSSH_SECRETS_PATH="$secrets" \
  RSSH_PUBLIC_HOST="${PUBLIC_HOST:-}" \
  python3 - "$@" <<'PY'
import json
import os
import re
import subprocess
import sys
import time
import uuid
from pathlib import Path
from urllib.parse import quote

command = os.environ["RSSH_COMMAND"]
config_path = Path(os.environ["RSSH_CONFIG_PATH"])
state_path = Path(os.environ["RSSH_STATE_PATH"])
links_path = Path(os.environ["RSSH_LINKS_PATH"])
secrets_path = Path(os.environ.get("RSSH_SECRETS_PATH") or "")
public_host_env = os.environ.get("RSSH_PUBLIC_HOST") or ""


def die(message, code=1):
    print(message, file=sys.stderr)
    sys.exit(code)


def load_json(path, fallback):
    if not path.exists():
        return fallback
    with path.open("r", encoding="utf-8") as handle:
        return json.load(handle)


def save_json(path, value, mode=0o644):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    with tmp.open("w", encoding="utf-8") as handle:
        json.dump(value, handle, indent=2, ensure_ascii=False)
        handle.write("\n")
    tmp.chmod(mode)
    tmp.replace(path)


def load_config():
    if not config_path.exists():
        die(f"Missing Xray config: {config_path}")
    return load_json(config_path, {})


def find_inbound(config):
    for inbound in config.get("inbounds", []):
        if inbound.get("protocol") == "vless":
            return inbound
    die("Could not find VLESS inbound in Xray config.")


def ensure_api_stats(config):
    config["stats"] = config.get("stats") or {}
    config["api"] = {
        "tag": "api",
        "services": ["StatsService", "HandlerService", "LoggerService"],
    }
    policy = config.setdefault("policy", {})
    levels = policy.setdefault("levels", {})
    levels["0"] = {
        **levels.get("0", {}),
        "statsUserUplink": True,
        "statsUserDownlink": True,
    }
    system = policy.setdefault("system", {})
    system.update({
        "statsInboundUplink": True,
        "statsInboundDownlink": True,
        "statsOutboundUplink": True,
        "statsOutboundDownlink": True,
    })

    inbounds = config.setdefault("inbounds", [])
    api_inbound = {
        "tag": "api",
        "listen": "127.0.0.1",
        "port": 10085,
        "protocol": "dokodemo-door",
        "settings": {"address": "127.0.0.1"},
    }
    for index, inbound in enumerate(inbounds):
        if inbound.get("tag") == "api":
            inbounds[index] = api_inbound
            break
    else:
        inbounds.append(api_inbound)

    routing = config.setdefault("routing", {})
    rules = routing.setdefault("rules", [])
    if not any(rule.get("outboundTag") == "api" for rule in rules):
        rules.insert(0, {
            "type": "field",
            "inboundTag": ["api"],
            "outboundTag": "api",
        })


def get_public_key():
    env_key = os.environ.get("PUBLIC_KEY") or ""
    if env_key:
        return env_key.strip()
    if secrets_path and secrets_path.exists():
        text = secrets_path.read_text(encoding="utf-8", errors="replace")
        match = re.search(r"REALITY public key:\s*(\S+)", text)
        if match:
            return match.group(1)
    die("Missing REALITY public key. Set PUBLIC_KEY=... or keep generated/reality-and-users.txt beside this script.")


def get_state():
    state = load_json(state_path, {"users": []})
    state.setdefault("users", [])
    return state


def bootstrap_state_from_config(config, state):
    if state["users"]:
        return state
    inbound = find_inbound(config)
    clients = inbound.get("settings", {}).get("clients", [])
    if not clients:
        return state
    now = int(time.time())
    for index, client in enumerate(clients, start=1):
        client_id = client.get("id")
        if not client_id:
            continue
        raw_name = (client.get("email") or f"imported-{index}").split("@", 1)[0]
        name = re.sub(r"[^A-Za-z0-9_.@-]", "-", raw_name)[:64] or f"imported-{index}"
        state["users"].append({
            "name": name,
            "id": client_id,
            "email": client.get("email") or f"{name}@rssh",
            "created_at": now,
            "updated_at": now,
            "expires_at": now + 3650 * 24 * 3600,
            "public_host": public_host_env,
            "max_online": 1,
            "quota_gb": 0,
            "removed_reason": "",
            "suspended_until": 0,
            "suspend_reason": "",
            "imported": True,
        })
    save_json(state_path, state, 0o600)
    return state


def normalize_name(name):
    if not re.fullmatch(r"[A-Za-z0-9_.@-]{1,64}", name):
        die("User name must be 1-64 chars: letters, numbers, dot, underscore, dash, or @.")
    return name


def parse_hours(value):
    try:
        hours = float(value)
    except ValueError:
        die("Hours must be a number.")
    if hours <= 0:
        die("Hours must be greater than zero.")
    return hours


def parse_positive_int(value, name):
    try:
        parsed = int(value)
    except ValueError:
        die(f"{name} must be an integer.")
    if parsed < 1:
        die(f"{name} must be at least 1.")
    return parsed


def parse_nonnegative_float(value, name):
    try:
        parsed = float(value)
    except ValueError:
        die(f"{name} must be a number.")
    if parsed < 0:
        die(f"{name} must be zero or greater.")
    return parsed


def find_user(state, key):
    for user in state["users"]:
        if user.get("name") == key or user.get("id") == key:
            return user
    return None


def link_for_user(config, user, public_host):
    inbound = find_inbound(config)
    port = inbound.get("port", 443)
    reality = inbound.get("streamSettings", {}).get("realitySettings", {})
    server_names = reality.get("serverNames") or []
    sni = server_names[0] if server_names else "www.google.com"
    short_ids = reality.get("shortIds") or [""]
    short_id = short_ids[0]
    public_key = get_public_key()
    host = public_host or user.get("public_host") or public_host_env or ""
    if not host:
        die("Public host is required. Pass it as the last argument or set PUBLIC_HOST=...")
    query = (
        "type=tcp"
        "&security=reality"
        f"&pbk={quote(public_key, safe='')}"
        "&fp=chrome"
        f"&sni={quote(sni, safe='')}"
        f"&sid={quote(short_id, safe='')}"
        "&flow=xtls-rprx-vision"
    )
    remark = quote(user.get("name") or user.get("email") or user["id"], safe="")
    return f"vless://{user['id']}@{host}:{port}?{query}#{remark}"


def sync_clients_and_links(config, state, public_host=""):
    inbound = find_inbound(config)
    clients = []
    active_users = []
    now = int(time.time())
    for user in state["users"]:
        if int(user.get("expires_at", 0)) <= now:
            user["expired"] = True
            continue
        if user.get("removed_reason") == "overused":
            user["expired"] = False
            active_users.append(user)
            continue
        if int(user.get("suspended_until", 0) or 0) > now:
            user["expired"] = False
            active_users.append(user)
            continue
        user["expired"] = False
        user["suspended_until"] = 0
        user["suspend_reason"] = ""
        active_users.append(user)
        clients.append({
            "id": user["id"],
            "flow": "xtls-rprx-vision",
            "email": user.get("email") or f"{user['name']}@rssh",
        })

    inbound.setdefault("settings", {})["clients"] = clients
    save_json(config_path, config)
    save_json(state_path, state, 0o600)

    links = []
    for user in active_users:
        host = public_host or user.get("public_host") or public_host_env
        if host:
            links.append(link_for_user(config, user, host))
    links_path.parent.mkdir(parents=True, exist_ok=True)
    links_path.write_text("\n".join(links) + ("\n" if links else ""), encoding="utf-8")
    return active_users


def format_time(epoch):
    return time.strftime("%Y-%m-%d %H:%M:%S UTC", time.gmtime(int(epoch)))


def parse_stats_output(output):
    try:
        parsed = json.loads(output)
        return {item.get("name"): int(item.get("value", 0)) for item in parsed.get("stat", []) if item.get("name")}
    except Exception:
        pass

    stats = {}
    current_name = None
    for line in output.splitlines():
        line = line.strip()
        if line.startswith("name:") and '"' in line:
            current_name = line.split('"', 2)[1]
        elif line.startswith("value:") and current_name:
            try:
                stats[current_name] = int(line.split(":", 1)[1].strip())
            except ValueError:
                pass
            current_name = None
    return stats


def query_xray_stats():
    try:
        result = subprocess.run(
            ["xray", "api", "statsquery", "--server=127.0.0.1:10085", "-pattern", "user>>>"],
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=3,
        )
    except Exception:
        return {}
    if result.returncode != 0:
        return {}
    return parse_stats_output(result.stdout)


def query_online_count(email):
    try:
        result = subprocess.run(
            ["xray", "api", "statsonline", "--server=127.0.0.1:10085", "-email", email],
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=3,
        )
    except Exception:
        return None
    if result.returncode != 0:
        return query_recent_ip_count(email)
    try:
        parsed = json.loads(result.stdout)
        for key in ("count", "online", "value"):
            if key in parsed:
                return int(parsed[key])
    except Exception:
        pass
    for token in reversed(result.stdout.replace("\n", " ").split()):
        try:
            return int(token)
        except ValueError:
            continue
    return 0


def query_recent_ip_count(email):
    try:
        result = subprocess.run(
            ["journalctl", "-u", "xray", "--since", "2 minutes ago", "--no-pager"],
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=4,
        )
    except Exception:
        return None
    if result.returncode != 0:
        return None
    escaped = re.escape(email)
    pattern = re.compile(r"from ([0-9a-fA-F:.]+):\d+ accepted .* email: " + escaped)
    ips = {match.group(1) for match in pattern.finditer(result.stdout)}
    return len(ips)


def enforce_limits(config, state):
    now = int(time.time())
    changed = False
    for user in state["users"]:
        if int(user.get("expires_at", 0) or 0) <= now:
            continue
        if user.get("removed_reason") == "overused":
            changed = True
            continue
        quota_gb = float(user.get("quota_gb", 0) or 0)
        if quota_gb > 0:
            used = int(user.get("usage_uplink_bytes", 0) or 0) + int(user.get("usage_downlink_bytes", 0) or 0)
            quota_bytes = int(quota_gb * 1024 * 1024 * 1024)
            if used >= quota_bytes:
                user["removed_reason"] = "overused"
                user["overused_at"] = now
                user["suspend_reason"] = f"usage exceeded quota {quota_gb:g} GB"
                changed = True
                continue
        suspended_until = int(user.get("suspended_until", 0) or 0)
        if suspended_until > now:
            changed = True
            continue
        if suspended_until and suspended_until <= now:
            user["suspended_until"] = 0
            user["suspend_reason"] = ""
            changed = True
        max_online = int(user.get("max_online", 1) or 1)
        email = user.get("email") or f"{user.get('name', '')}@rssh"
        online = query_online_count(email)
        user["last_online"] = online if online is not None else 0
        user["online_checked_at"] = now
        if online is not None and online > max_online:
            user["suspended_until"] = now + 5 * 60
            user["suspend_reason"] = f"online sessions {online} exceeded limit {max_online}"
            user["last_limit_violation_at"] = now
            changed = True
    active = sync_clients_and_links(config, state, public_host_env)
    return changed, active


def snapshot_usage(state):
    stats = query_xray_stats()
    now = int(time.time())
    for user in state["users"]:
        email = user.get("email") or f"{user.get('name', '')}@rssh"
        runtime_up = int(stats.get(f"user>>>{email}>>>traffic>>>uplink", 0))
        runtime_down = int(stats.get(f"user>>>{email}>>>traffic>>>downlink", 0))
        last_up = int(user.get("usage_last_runtime_uplink", 0) or 0)
        last_down = int(user.get("usage_last_runtime_downlink", 0) or 0)
        delta_up = runtime_up - last_up if runtime_up >= last_up else runtime_up
        delta_down = runtime_down - last_down if runtime_down >= last_down else runtime_down
        user["usage_uplink_bytes"] = int(user.get("usage_uplink_bytes", 0) or 0) + max(delta_up, 0)
        user["usage_downlink_bytes"] = int(user.get("usage_downlink_bytes", 0) or 0) + max(delta_down, 0)
        user["usage_last_runtime_uplink"] = runtime_up
        user["usage_last_runtime_downlink"] = runtime_down
        user["usage_updated_at"] = now
    save_json(state_path, state, 0o600)


args = sys.argv[1:]
config = load_config()
ensure_api_stats(config)
state = get_state()
state = bootstrap_state_from_config(config, state)

if command == "snapshot-usage":
    snapshot_usage(state)
    print("Usage snapshot saved.")

elif command == "add":
    if len(args) not in (2, 3):
        die("Usage: add <name> <hours> [public-host]")
    name = normalize_name(args[0])
    hours = parse_hours(args[1])
    public_host = args[2] if len(args) == 3 else public_host_env
    if not public_host:
        die("Public host is required. Run: sudo rssh-users set-host YOUR_IP")
    existing = find_user(state, name)
    now = int(time.time())
    expires_at = now + int(hours * 3600)
    if existing:
        existing["expires_at"] = expires_at
        existing["public_host"] = public_host
        existing["updated_at"] = now
        existing["max_online"] = int(existing.get("max_online", 1) or 1)
        existing["quota_gb"] = float(existing.get("quota_gb", 0) or 0)
        existing["removed_reason"] = ""
        existing["suspend_reason"] = ""
        user = existing
    else:
        user = {
            "name": name,
            "id": str(uuid.uuid4()),
            "email": f"{name}@rssh",
            "created_at": now,
            "updated_at": now,
            "expires_at": expires_at,
            "public_host": public_host,
            "max_online": 1,
            "quota_gb": 0,
            "removed_reason": "",
            "suspended_until": 0,
            "suspend_reason": "",
        }
        state["users"].append(user)
    sync_clients_and_links(config, state, public_host)
    print(f"USER {user['name']}")
    print(f"UUID {user['id']}")
    print(f"EXPIRES {format_time(user['expires_at'])}")
    print(link_for_user(config, user, public_host))

elif command == "remove":
    if len(args) != 1:
        die("Usage: remove <name-or-uuid>")
    key = args[0]
    before = len(state["users"])
    state["users"] = [user for user in state["users"] if user.get("name") != key and user.get("id") != key]
    if len(state["users"]) == before:
        die("User not found.", 2)
    sync_clients_and_links(config, state, public_host_env)
    print("Removed.")

elif command == "prune":
    active = sync_clients_and_links(config, state, public_host_env)
    print(f"Active users: {len(active)}")

elif command == "enforce-limits":
    changed, active = enforce_limits(config, state)
    print(f"Active users: {len(active)}")
    print(f"Limits changed config: {'yes' if changed else 'no'}")

elif command == "set-max-online":
    if len(args) != 2:
        die("Usage: set-max-online <name-or-uuid> <count>")
    user = find_user(state, args[0])
    if not user:
        die("User not found.", 2)
    user["max_online"] = parse_positive_int(args[1], "max_online")
    user["updated_at"] = int(time.time())
    sync_clients_and_links(config, state, public_host_env)
    print(f"{user['name']} max_online={user['max_online']}")

elif command == "set-quota-gb":
    if len(args) != 2:
        die("Usage: set-quota-gb <name-or-uuid> <gb>")
    user = find_user(state, args[0])
    if not user:
        die("User not found.", 2)
    user["quota_gb"] = parse_nonnegative_float(args[1], "quota_gb")
    user["updated_at"] = int(time.time())
    if user.get("removed_reason") == "overused":
        used = int(user.get("usage_uplink_bytes", 0) or 0) + int(user.get("usage_downlink_bytes", 0) or 0)
        quota_bytes = int(float(user["quota_gb"]) * 1024 * 1024 * 1024)
        if user["quota_gb"] == 0 or used < quota_bytes:
            user["removed_reason"] = ""
            user["suspend_reason"] = ""
    sync_clients_and_links(config, state, public_host_env)
    print(f"{user['name']} quota_gb={user['quota_gb']:g}")

elif command == "set-host":
    if len(args) != 1:
        die("Usage: set-host <public-host>")
    host = args[0].strip()
    if not host or any(ch.isspace() for ch in host):
        die("Invalid public host.")
    env_path = Path(os.environ.get("ENV_PATH") or "/etc/rssh-users.env")
    env_path.write_text(f"PUBLIC_HOST={host}\n", encoding="utf-8")
    env_path.chmod(0o600)
    for user in state["users"]:
        user["public_host"] = host
    sync_clients_and_links(config, state, host)
    print(f"PUBLIC_HOST={host}")

elif command == "list":
    now = int(time.time())
    if not state["users"]:
        print("No users.")
    for user in state["users"]:
        expires_at = int(user.get("expires_at", 0))
        status = "ACTIVE" if expires_at > now else "EXPIRED"
        total = int(user.get("usage_uplink_bytes", 0) or 0) + int(user.get("usage_downlink_bytes", 0) or 0)
        suspended_until = int(user.get("suspended_until", 0) or 0)
        suspended = f" suspended_until={format_time(suspended_until)}" if suspended_until > now else ""
        removed = f" removed_reason={user.get('removed_reason')}" if user.get("removed_reason") else ""
        print(f"{status:7} {user.get('name','')} {user.get('id','')} expires={format_time(expires_at)} usage_bytes={total} max_online={int(user.get('max_online', 1) or 1)} quota_gb={float(user.get('quota_gb', 0) or 0):g}{suspended}{removed}")

elif command == "link":
    if len(args) not in (1, 2):
        die("Usage: link <name-or-uuid> [public-host]")
    user = find_user(state, args[0])
    if not user:
        die("User not found.", 2)
    if int(user.get("expires_at", 0)) <= int(time.time()):
        die("User is expired.", 3)
    print(link_for_user(config, user, args[1] if len(args) == 2 else public_host_env))

else:
    die(f"Unknown command: {command}")
PY
}

restart_xray() {
  if command -v systemctl >/dev/null 2>&1; then
    xray -test -config "$CONFIG_PATH"
    systemctl restart "$SERVICE_NAME"
  else
    echo "systemctl not available; restart Xray manually."
  fi
}

change_and_restart() {
  run_python snapshot-usage >/dev/null 2>&1 || true

  backup_path "$CONFIG_PATH"
  backup_path "$STATE_PATH"
  backup_path "$LINKS_PATH"

  if ! run_python "$@"; then
    restore_path "$CONFIG_PATH"
    restore_path "$STATE_PATH"
    restore_path "$LINKS_PATH"
    echo "Change failed; restored previous RSSH files." >&2
    exit 1
  fi

  if ! xray -test -config "$CONFIG_PATH"; then
    restore_path "$CONFIG_PATH"
    restore_path "$STATE_PATH"
    restore_path "$LINKS_PATH"
    systemctl restart "$SERVICE_NAME" 2>/dev/null || true
    echo "Xray rejected the new config; restored previous RSSH files." >&2
    exit 1
  fi

  if command -v systemctl >/dev/null 2>&1; then
    if [[ "${1:-}" != "enforce-limits" ]] || grep -q "Limits changed config: yes" "$CONFIG_PATH.rssh-last-output" 2>/dev/null; then
      systemctl restart "$SERVICE_NAME"
    fi
  else
    echo "systemctl not available; restart Xray manually."
  fi

  clear_backup "$CONFIG_PATH"
  clear_backup "$STATE_PATH"
  clear_backup "$LINKS_PATH"
}

doctor() {
  echo "RSSH doctor"
  echo "--- public host"
  if [[ -f "$ENV_PATH" ]]; then
    cat "$ENV_PATH"
  else
    echo "missing $ENV_PATH"
  fi

  echo "--- users"
  run_python list || true

  echo "--- xray config test"
  xray -test -config "$CONFIG_PATH"

  echo "--- xray service"
  systemctl is-active "$SERVICE_NAME" 2>/dev/null || true

  echo "--- listeners"
  ss -lntp 2>/dev/null | grep -E ':443|:31080|:9011|:8080' || true

  echo "--- config clients"
  python3 - "$CONFIG_PATH" <<'PY'
import json, sys
c=json.load(open(sys.argv[1]))
clients=c["inbounds"][0]["settings"].get("clients", [])
for user in clients:
    print(user.get("email", ""), user.get("id", ""))
print("total:", len(clients))
PY

  echo "--- links"
  if [[ -f "$LINKS_PATH" ]]; then
    cat "$LINKS_PATH"
  else
    echo "missing $LINKS_PATH"
  fi

  echo "--- xray stats api"
  xray api statsquery --server=127.0.0.1:10085 -pattern "user>>>" 2>/dev/null | head -80 || true

  echo "--- online users"
  xray api statsgetallonlineusers --server=127.0.0.1:10085 2>/dev/null || true
}

main() {
  local command="${1:-}"
  if [[ -z "$command" || "$command" == "-h" || "$command" == "--help" ]]; then
    usage
    exit 0
  fi
  shift || true

  need_root_for_write "$command"

  case "$command" in
    add|remove|prune|set-host|set-max-online|set-quota-gb)
      change_and_restart "$command" "$@"
      ;;
    enforce-limits)
      output="$(run_python "$command" "$@")"
      printf '%s\n' "$output"
      if printf '%s\n' "$output" | grep -q "Limits changed config: yes"; then
        xray -test -config "$CONFIG_PATH"
        systemctl restart "$SERVICE_NAME"
      fi
      ;;
    snapshot-usage)
      run_python "$command" "$@"
      ;;
    list|link)
      run_python "$command" "$@"
      ;;
    doctor)
      doctor
      ;;
    *)
      usage
      exit 1
      ;;
  esac
}

main "$@"

