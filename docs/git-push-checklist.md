# Git Push Checklist

Use this before pushing the repo to GitHub or another remote.

## Do Not Commit

These are intentionally ignored:

```text
backups/
dist/
downloads/
logs/
tools/
build/
config/*.ini
config/*link*.txt
*_ed25519
pc1_to_pc2_rssh_ed25519
```

They may contain private keys, passwords, generated VPN links, UUIDs, live IPs, backup archives, logs, or downloaded binaries.

## Safe To Commit

Expected source/documentation files:

```text
.gitignore
CMakeLists.txt
README.md
Build-SeparateBundles.ps1
pc1/*.ps1
pc2/*.ps1
pc2/*.cmd
pc2-linux/*.sh
pc2-linux/*.py
pc2-filebrowser/*.sh
pc2-filebrowser/*.py
pc2-filebrowser/*.html
src/*.cpp
src/*.h
docs/*.md
```

## Pre-Push Commands

```powershell
git status --short
git status --ignored --short
rg -n "Salar@|BEGIN OPENSSH PRIVATE KEY|PRIVATE KEY|vless://|Password:|ADMIN_PASSWORD|87\\.107\\." .
cmake -S . -B build
cmake --build build --config Release
```

The `rg` command may find sanitized documentation references. Do not push if it finds real passwords, private keys, or active generated links in files that are not ignored.

## Recommended First Commit

```powershell
git add .gitignore README.md CMakeLists.txt Build-SeparateBundles.ps1 pc1 pc2 pc2-linux pc2-filebrowser src docs
git status --short
git commit -m "Initial RSSH toolkit"
```
