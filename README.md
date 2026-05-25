# RSSH

RSSH is a Windows/Linux reverse-tunnel toolkit for routing a public VPS inbound through a private PC-side SOCKS proxy. It started as an always-on PC1 -> PC2 reverse SSH design and now also includes a manual personal mode where the tunnel and public VPN listener are opened only while in use.

The repository contains scripts and lightweight Win32 tray apps for:

- opening and closing a manual reverse SSH tunnel from PC1 to PC2
- installing a personal Xray VLESS REALITY service on a Linux VPS
- deploying a public FileBrowser service and static landing portal
- building Windows tray apps with CMake
- preparing offline bundles for machines with limited or no direct internet access

## Current Recommended Mode

Manual personal mode:

```text
client -> VPS personal Xray :9444
       -> VPS localhost SOCKS 127.0.0.1:33080
       -> SSH reverse tunnel
       -> PC1 v2rayN SOCKS 127.0.0.1:10808
       -> upstream internet
```

When closed, the personal Xray service and reverse tunnel are stopped. FileBrowser and the public portal can remain online independently.

## Main Components

```text
pc1/
  Open-ManualTunnel.ps1       Open the manual tunnel and start the PC2 personal service
  Close-ManualTunnel.ps1      Close the tunnel and stop the PC2 personal service
  Watch-ManualTunnel.ps1      Session-only repair guard while manual mode is open
  Setup-ManualPc2.ps1         Bootstrap PC2 manual mode from PC1

pc2-linux/
  Install-PersonalEdge.sh     Install stopped-by-default personal Xray service

pc2-filebrowser/
  Install-FileBrowser.sh      Install FileBrowser on :9443
  FilePortalServer.py         Static portal on :80 and :443

src/
  rssh_manual_pc1.cpp         Manual PC1 tray app
  rssh_pc1.cpp                Original PC1 tray app
  rssh_pc2.cpp                Original Windows PC2 tray app
```

## Screen Shots

<img width="760" height="686" alt="597637697-4b1e339d-799d-436b-820a-c310df1f45ce" src="https://github.com/user-attachments/assets/89785595-5782-4af8-8ea6-2a4a2ac909be" />

## Build

Prerequisites:

- Windows 10/11
- CMake
- Visual Studio Build Tools with C++ workload
- OpenSSH client

Build:

```powershell
cmake -S . -B build
cmake --build build --config Release
```

Manual app output:

```text
build\Release\rssh-manual-pc1.exe
```

## Documentation

- [Manual personal mode](docs/manual-personal-mode.md)
- [Topology summary](docs/topology-summary.md)
- [FileBrowser service](docs/filebrowser-pc2.md)
- [PC2 active layout](docs/pc2-active-layout.md)
- [Hardening notes](docs/pc2-hardening-2026-05-13.md)
- [Git push checklist](docs/git-push-checklist.md)

## Security Notes

Do not commit live secrets or generated operational state. The `.gitignore` intentionally excludes:

- private SSH keys
- live `config/*.ini`
- generated v2rayNG links
- backups
- logs
- downloaded/bundled binaries
- packaged `dist/` bundles

Use local config files for real hosts, keys, UUIDs, passwords, and links.
