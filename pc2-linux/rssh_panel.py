#!/usr/bin/env python3
import base64
import hashlib
import hmac
import html
import http.server
import json
import os
import secrets
import subprocess
import time
import urllib.parse
from http import cookies
from pathlib import Path

HOST = os.environ.get("RSSH_PANEL_HOST", "127.0.0.1")
PORT = int(os.environ.get("RSSH_PANEL_PORT", "8080"))
STATE_PATH = Path(os.environ.get("RSSH_STATE_PATH", "/usr/local/etc/xray/rssh-users.json"))
LINKS_PATH = Path(os.environ.get("RSSH_LINKS_PATH", "/usr/local/etc/xray/v2rayng-links.txt"))
ENV_PATH = Path(os.environ.get("RSSH_ENV_PATH", "/etc/rssh-users.env"))
SECRET_PATH = Path(os.environ.get("RSSH_PANEL_SECRET_PATH", "/etc/rssh-panel.secret"))
PASSWORD_PATH = Path(os.environ.get("RSSH_PANEL_PASSWORD_PATH", "/etc/rssh-panel.password"))
XRAY_API_SERVER = os.environ.get("XRAY_API_SERVER", "127.0.0.1:10085")


def ensure_secret(path: Path) -> str:
    path.parent.mkdir(parents=True, exist_ok=True)
    if not path.exists():
        path.write_text(secrets.token_urlsafe(48) + "\n", encoding="utf-8")
        path.chmod(0o600)
    return path.read_text(encoding="utf-8").strip()


def ensure_password(path: Path) -> str:
    path.parent.mkdir(parents=True, exist_ok=True)
    if not path.exists():
        password = secrets.token_urlsafe(14)
        path.write_text(password + "\n", encoding="utf-8")
        path.chmod(0o600)
        print(f"RSSH panel initial password: {password}", flush=True)
    return path.read_text(encoding="utf-8").strip()


SECRET = ensure_secret(SECRET_PATH).encode("utf-8")
ADMIN_PASSWORD = ensure_password(PASSWORD_PATH)


def read_public_host() -> str:
    if not ENV_PATH.exists():
        return ""
    for line in ENV_PATH.read_text(encoding="utf-8", errors="replace").splitlines():
        if line.startswith("PUBLIC_HOST="):
            return line.split("=", 1)[1].strip()
    return ""


def load_state():
    if not STATE_PATH.exists():
        return {"users": []}
    try:
        with STATE_PATH.open("r", encoding="utf-8") as handle:
            state = json.load(handle)
    except Exception:
        return {"users": []}
    state.setdefault("users", [])
    return state


def run_command(args):
    env = os.environ.copy()
    env.setdefault("PUBLIC_HOST", read_public_host())
    result = subprocess.run(args, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env, timeout=30)
    return result.returncode, result.stdout


def parse_stats_output(output: str):
    try:
        parsed = json.loads(output)
        return {item.get("name"): int(item.get("value", 0)) for item in parsed.get("stat", []) if item.get("name")}
    except Exception:
        pass

    stats = {}
    current_name = None
    for line in output.splitlines():
        line = line.strip()
        if line.startswith("name:"):
            current_name = line.split('"', 2)[1] if '"' in line else None
        elif line.startswith("value:") and current_name:
            try:
                stats[current_name] = int(line.split(":", 1)[1].strip())
            except ValueError:
                pass
            current_name = None
    return stats


def xray_user_stats():
    code, output = run_command(["xray", "api", "statsquery", "--server", XRAY_API_SERVER, "-pattern", "user>>>"])
    if code != 0:
        return {}, output.strip()
    return parse_stats_output(output), ""


def xray_online_count(email: str):
    code, output = run_command(["xray", "api", "statsonline", "--server", XRAY_API_SERVER, "-email", email])
    if code != 0:
        return recent_ip_count(email)
    for token in reversed(output.replace("\n", " ").split()):
        try:
            return int(token)
        except ValueError:
            continue
    return 0


def recent_ip_count(email: str):
    return len(recent_ips(email))


def recent_ips(email: str):
    code, output = run_command(["journalctl", "-u", "xray", "--since", "2 minutes ago", "--no-pager"])
    if code != 0:
        return []
    import re
    pattern = re.compile(r"from ([0-9a-fA-F:.]+):\d+ accepted .* email: " + re.escape(email))
    return sorted({match.group(1) for match in pattern.finditer(output)})


def online_display(email: str):
    code, output = run_command(["xray", "api", "statsonline", "--server", XRAY_API_SERVER, "-email", email])
    if code == 0:
        for token in reversed(output.replace("\n", " ").split()):
            try:
                return int(token), "Xray API"
            except ValueError:
                continue
        return 0, "Xray API"
    ips = recent_ips(email)
    return len(ips), "\n".join(ips) if ips else "No recent IPs in last 2 minutes"


def human_bytes(value):
    try:
        value = float(value)
    except Exception:
        return "-"
    units = ["B", "KB", "MB", "GB", "TB"]
    for unit in units:
        if value < 1024 or unit == units[-1]:
            return f"{value:.1f} {unit}" if unit != "B" else f"{int(value)} B"
        value /= 1024


def usage_from_state(user):
    return int(user.get("usage_uplink_bytes", 0) or 0), int(user.get("usage_downlink_bytes", 0) or 0)


def sign(value: str) -> str:
    digest = hmac.new(SECRET, value.encode("utf-8"), hashlib.sha256).digest()
    return base64.urlsafe_b64encode(digest).decode("ascii").rstrip("=")


def make_session() -> str:
    value = secrets.token_urlsafe(24)
    return f"{value}.{sign(value)}"


def valid_session(value: str) -> bool:
    if "." not in value:
        return False
    raw, sig = value.rsplit(".", 1)
    return hmac.compare_digest(sign(raw), sig)


def fmt_time(epoch) -> str:
    try:
        epoch = int(epoch)
    except Exception:
        return "-"
    return time.strftime("%Y-%m-%d %H:%M:%S UTC", time.gmtime(epoch))


def page(title, body, notice=""):
    notice_html = f'<div class="notice">{html.escape(notice)}</div>' if notice else ""
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{html.escape(title)}</title>
<style>
body {{ font-family: Segoe UI, Arial, sans-serif; margin: 0; background: #f4f6f8; color: #18212f; }}
header {{ background: #172033; color: white; padding: 16px 24px; display: flex; justify-content: space-between; align-items: center; }}
main {{ max-width: 1180px; margin: 24px auto; padding: 0 16px; }}
section {{ background: white; border: 1px solid #d9e0ea; border-radius: 8px; padding: 16px; margin-bottom: 16px; }}
h1 {{ font-size: 22px; margin: 0; }}
h2 {{ font-size: 17px; margin: 0 0 14px; }}
input, button {{ font: inherit; padding: 8px 10px; border-radius: 6px; border: 1px solid #bac4d3; }}
button {{ background: #172033; color: white; cursor: pointer; border-color: #172033; }}
button.secondary {{ background: white; color: #172033; }}
form.inline {{ display: inline; }}
.grid {{ display: grid; grid-template-columns: repeat(auto-fit, minmax(180px, 1fr)); gap: 10px; }}
table {{ width: 100%; border-collapse: collapse; }}
th, td {{ border-bottom: 1px solid #e5e9f0; padding: 9px; text-align: left; vertical-align: top; }}
th {{ background: #f8fafc; font-weight: 600; }}
code, textarea {{ font-family: Consolas, monospace; }}
textarea {{ width: 100%; min-height: 72px; box-sizing: border-box; }}
.notice {{ background: #e9f5ff; border: 1px solid #a7d4ff; padding: 10px 12px; border-radius: 6px; margin-bottom: 16px; white-space: pre-wrap; }}
.bad {{ color: #9b1c1c; }}
.muted {{ color: #667085; }}
</style>
</head>
<body>
<header><h1>RSSH Panel</h1><div>{html.escape(read_public_host() or "PUBLIC_HOST not set")}</div></header>
<main>{notice_html}{body}</main>
</body>
</html>"""


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        return

    def is_logged_in(self):
        cookie = cookies.SimpleCookie(self.headers.get("Cookie"))
        morsel = cookie.get("rssh_session")
        return bool(morsel and valid_session(morsel.value))

    def send_html(self, text, status=200, set_cookie=None):
        data = text.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        if set_cookie:
            self.send_header("Set-Cookie", set_cookie)
        self.end_headers()
        self.wfile.write(data)

    def redirect(self, path):
        self.send_response(303)
        self.send_header("Location", path)
        self.end_headers()

    def read_form(self):
        length = int(self.headers.get("Content-Length", "0"))
        data = self.rfile.read(length).decode("utf-8")
        values = urllib.parse.parse_qs(data)
        return {key: vals[0] if vals else "" for key, vals in values.items()}

    def require_login(self):
        if self.is_logged_in():
            return True
        self.redirect("/login")
        return False

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        if parsed.path == "/login":
            self.send_html(page("Login", """
<section>
<h2>Admin Login</h2>
<form method="post" action="/login" class="grid">
<input type="password" name="password" placeholder="Panel password" autofocus>
<button>Login</button>
</form>
</section>"""))
            return
        if parsed.path == "/logout":
            self.send_response(303)
            self.send_header("Location", "/login")
            self.send_header("Set-Cookie", "rssh_session=; Max-Age=0; Path=/; HttpOnly; SameSite=Strict")
            self.end_headers()
            return
        if not self.require_login():
            return
        if parsed.path == "/":
            self.show_index()
            return
        if parsed.path == "/link":
            query = urllib.parse.parse_qs(parsed.query)
            name = (query.get("user") or [""])[0]
            code, output = run_command(["rssh-users", "link", name])
            self.send_html(page("User Link", f"""
<section>
<h2>{html.escape(name)} link</h2>
<textarea readonly>{html.escape(output.strip())}</textarea>
<p><a href="/">Back</a></p>
</section>""", "" if code == 0 else output))
            return
        self.send_error(404)

    def do_POST(self):
        parsed = urllib.parse.urlparse(self.path)
        form = self.read_form()
        if parsed.path == "/login":
            if hmac.compare_digest(form.get("password", ""), ADMIN_PASSWORD):
                session = make_session()
                self.send_response(303)
                self.send_header("Location", "/")
                self.send_header("Set-Cookie", f"rssh_session={session}; Path=/; HttpOnly; SameSite=Strict")
                self.end_headers()
            else:
                self.send_html(page("Login", "<section><h2>Admin Login</h2><p class=\"bad\">Wrong password.</p></section>"), 403)
            return
        if not self.require_login():
            return
        notice = ""
        if parsed.path == "/add":
            name = form.get("name", "").strip()
            hours = form.get("hours", "").strip()
            host = form.get("host", "").strip() or read_public_host()
            code, notice = run_command(["rssh-users", "add", name, hours, host])
        elif parsed.path == "/remove":
            code, notice = run_command(["rssh-users", "remove", form.get("user", "")])
        elif parsed.path == "/set-host":
            code, notice = run_command(["rssh-users", "set-host", form.get("host", "").strip()])
        elif parsed.path == "/set-max-online":
            code, notice = run_command(["rssh-users", "set-max-online", form.get("user", ""), form.get("max_online", "1")])
        elif parsed.path == "/set-quota-gb":
            code, notice = run_command(["rssh-users", "set-quota-gb", form.get("user", ""), form.get("quota_gb", "0")])
        elif parsed.path == "/enforce-limits":
            code, notice = run_command(["rssh-users", "enforce-limits"])
        elif parsed.path == "/prune":
            code, notice = run_command(["rssh-users", "prune"])
        elif parsed.path == "/restart":
            code, notice = run_command(["systemctl", "restart", "xray"])
        else:
            self.send_error(404)
            return
        self.show_index(notice)

    def show_index(self, notice=""):
        state = load_state()
        stats, stats_error = xray_user_stats()
        now = int(time.time())
        rows = []
        for user in state.get("users", []):
            expires = int(user.get("expires_at", 0) or 0)
            status = "ACTIVE" if expires > now else "EXPIRED"
            suspended_until = int(user.get("suspended_until", 0) or 0)
            if suspended_until > now:
                status = "SUSPENDED"
            if user.get("removed_reason") == "overused":
                status = "OVERUSED"
            name = html.escape(user.get("name", ""))
            email_raw = user.get("email") or f"{user.get('name', '')}@rssh"
            email = html.escape(email_raw)
            uid = html.escape(user.get("id", ""))
            saved_up, saved_down = usage_from_state(user)
            up = saved_up
            down = saved_down
            online, online_title = online_display(email_raw)
            online_text = str(online)
            max_online = int(user.get("max_online", 1) or 1)
            quota_gb = float(user.get("quota_gb", 0) or 0)
            suspend_reason = html.escape(user.get("suspend_reason", ""))
            rows.append(f"""
<tr>
<td>{status}<br><span class="muted">{suspend_reason}</span></td>
<td>{name}</td>
<td>{email}</td>
<td><code>{uid}</code></td>
<td>{html.escape(fmt_time(expires))}</td>
<td>{html.escape(human_bytes(up + down))}<br><span class="muted">quota {quota_gb:g} GB<br>up {html.escape(human_bytes(up))} / down {html.escape(human_bytes(down))}</span></td>
<td title="{html.escape(online_title)}">{html.escape(online_text)} / {max_online}</td>
<td class="muted">{html.escape(str(user.get("speed_mbps") or "not enforced by Xray core"))}</td>
<td>
<a href="/link?user={urllib.parse.quote(user.get('name',''))}">link</a>
<form method="post" action="/set-max-online" class="inline">
<input type="hidden" name="user" value="{name}">
<input name="max_online" value="{max_online}" style="width:46px">
<button class="secondary">Set max</button>
</form>
<form method="post" action="/set-quota-gb" class="inline">
<input type="hidden" name="user" value="{name}">
<input name="quota_gb" value="{quota_gb:g}" style="width:58px">
<button class="secondary">Set GB</button>
</form>
<form method="post" action="/remove" class="inline"><input type="hidden" name="user" value="{name}"><button class="secondary">Remove</button></form>
</td>
</tr>""")
        body = f"""
<section>
<h2>Overview</h2>
<div class="grid">
<div><strong>Stats API</strong><br>{html.escape("OK" if not stats_error else stats_error)}</div>
<div><strong>Users</strong><br>{len(state.get("users", []))}</div>
<div><strong>Public host</strong><br>{html.escape(read_public_host() or "-")}</div>
</div>
</section>
<section>
<h2>Add User</h2>
<form method="post" action="/add" class="grid">
<input name="name" placeholder="username" required>
<input name="hours" placeholder="hours, e.g. 24" required>
<input name="host" placeholder="public host" value="{html.escape(read_public_host())}">
<button>Add and Generate Link</button>
</form>
<p class="muted">Hours and data quota are enforced automatically. Quota 0 means unlimited. Max online defaults to 1 and over-limit users are temporarily suspended for 5 minutes. Per-user speed is shown as not enforced because Xray core does not provide reliable per-UUID speed caps.</p>
</section>
<section>
<h2>Server</h2>
<form method="post" action="/set-host" class="grid">
<input name="host" placeholder="PC2_PUBLIC_IP_OR_HOST" value="{html.escape(read_public_host())}">
<button>Save Public Host</button>
<button formaction="/prune">Prune Expired</button>
<button formaction="/enforce-limits">Enforce Limits</button>
<button formaction="/restart">Restart Xray</button>
</form>
</section>
<section>
<h2>Users</h2>
<table>
<tr><th>Status</th><th>Name</th><th>Email</th><th>UUID</th><th>Expires</th><th>Usage</th><th>Online</th><th>Speed</th><th>Actions</th></tr>
{''.join(rows) if rows else '<tr><td colspan="9">No users.</td></tr>'}
</table>
</section>
<section>
<h2>All Links</h2>
<textarea readonly>{html.escape(LINKS_PATH.read_text(encoding='utf-8') if LINKS_PATH.exists() else '')}</textarea>
</section>
<p><a href="/logout">Logout</a></p>
"""
        self.send_html(page("RSSH Panel", body, notice))


if __name__ == "__main__":
    httpd = http.server.ThreadingHTTPServer((HOST, PORT), Handler)
    print(f"RSSH panel listening on http://{HOST}:{PORT}", flush=True)
    httpd.serve_forever()

