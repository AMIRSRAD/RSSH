# Project Overview

RSSH has three deployable paths.

## Manual Personal Mode

Manual mode is the current preferred VPN path. The PC1 user opens the tunnel only when needed.

```text
client -> PC2 :9444 -> Xray -> PC2 127.0.0.1:33080 -> SSH reverse tunnel -> PC1 127.0.0.1:10808
```

Important behavior:

- `personal-edge-xray.service` is stopped when closed.
- `33080` is localhost-only on PC2.
- `Watch-ManualTunnel.ps1` runs only during an open manual session.
- Closing the tunnel removes the session marker, stops the watcher, kills stale `33080` listeners, and stops the personal Xray service.

## File Sharing

The file sharing path is independent from the VPN path.

```text
public browser -> PC2 :80/:443 static portal
public browser -> PC2 :9443 FileBrowser
```

The portal links to FileBrowser. FileBrowser uses a self-signed TLS certificate unless replaced by a trusted certificate.

## Legacy/Always-On Mode

The older always-on path is still present in the repo for reference and compatibility.

```text
client -> PC2 Xray/3x-ui -> PC2 localhost SOCKS -> persistent PC1 reverse SSH tunnel -> PC1 v2rayN
```

Prefer manual mode when the goal is explicit open/close behavior.
