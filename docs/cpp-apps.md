# RSSH C++ Tray Apps

This project defines two Windows-only tray apps:

- `rssh-pc1.exe`
- `rssh-pc2.exe`

They use plain Win32 API and wrap the working PowerShell scripts in `pc1\` and `pc2\`.

## Build Prerequisite

Install Visual Studio Build Tools with the C++ workload, or another CMake-compatible Windows C++ compiler.

This machine successfully configured and built with Visual Studio 17 2022 / MSVC.

## Build

From the repo root:

```powershell
cmake -S . -B build
cmake --build build --config Release
```

Built executables are written to:

```text
build\Release\rssh-pc1.exe
build\Release\rssh-pc2.exe
```

## Config

Edit:

```text
config\pc1.ini
config\pc2.ini
```

The defaults match the currently working setup:

```text
pc2 host: 151.239.33.94
pc2 SSH port: 2222
pc2 Xray port: 443
pc1 SOCKS: 127.0.0.1:10808
pc2 tunnel SOCKS: 127.0.0.1:31080
SNI: www.google.com
```

## Notes

- The apps do not replace OpenSSH, Xray, or v2rayNG.
- The apps do not regenerate REALITY keys.
- Setup and repair actions still call the existing PowerShell scripts.
- The pc1 app can start/stop the reverse tunnel and copy the generated client link.
- The pc2 app can restart Xray, run setup/repair as admin, and copy the active client link.
