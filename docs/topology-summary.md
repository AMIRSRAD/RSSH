# RSSH Topology Summary

## Diagram

```mermaid
flowchart LR
    userA["Users Group A<br/>VLESS/REALITY :443"] --> pc2a["PC2 VPS<br/>PC2_PUBLIC_IP_OR_HOST:443<br/>3x-ui inbound-443"]
    pc2a --> outA["Xray outbound: to-pc1<br/>SOCKS 127.0.0.1:31080"]
    outA --> sshA["Reverse SSH tunnel<br/>PC1-1 -> PC2:9011<br/>-R 127.0.0.1:31080:127.0.0.1:10808"]
    sshA --> pc1a["PC1-1<br/>v2rayN SOCKS<br/>127.0.0.1:10808"]
    pc1a --> upA["PC1-1 selected<br/>v2rayN upstream config"]
    upA --> internetA["Internet<br/>exit IP: 89.106.83.53"]

    userB["Users Group B<br/>VLESS/REALITY :8443"] --> pc2b["PC2 VPS<br/>PC2_PUBLIC_IP_OR_HOST:8443<br/>3x-ui inbound-8443"]
    pc2b --> outB["Xray outbound: to-pc1-2<br/>SOCKS 127.0.0.1:32080"]
    outB --> sshB["Reverse SSH tunnel<br/>PC1-2 -> PC2:9011<br/>-R 127.0.0.1:32080:127.0.0.1:10808"]
    sshB --> pc1b["PC1-2<br/>v2rayN SOCKS<br/>127.0.0.1:10808"]
    pc1b --> upB["PC1-2 selected<br/>v2rayN upstream config"]
    upB --> internetB["Internet<br/>exit IP: 193.29.139.169"]

    admin["Admin PC/browser"] --> panelTunnel["SSH local tunnel<br/>PC -> PC2:9011<br/>-L 2053:127.0.0.1:2053"]
    panelTunnel --> panel["3x-ui panel<br/>127.0.0.1:2053 only"]
```

## PC2 VPS

- Public IP: `PC2_PUBLIC_IP_OR_HOST`
- SSH: `9011`
- 3x-ui panel: `127.0.0.1:2053` only, accessed through SSH tunnel
- Public VPN inbound A: `443`
- Public VPN inbound B: `8443`
- Public file sharing: `9443`

## Reverse Tunnels

```text
PC1-1 -> PC2 SSH :9011
-R 127.0.0.1:31080:127.0.0.1:10808

PC1-2 -> PC2 SSH :9011
-R 127.0.0.1:32080:127.0.0.1:10808
```

## 3x-ui Routing

```text
inbound-443  -> outbound to-pc1   -> SOCKS 127.0.0.1:31080
inbound-8443 -> outbound to-pc1-2 -> SOCKS 127.0.0.1:32080
```

## Verified Exit Paths

```text
31080 / PC1-1 path: 89.106.83.53
32080 / PC1-2 path: 193.29.139.169
```

## Visibility

PC1 networks can see:

- SSH connection to `PC2_PUBLIC_IP_OR_HOST:9011`
- The selected v2rayN upstream proxy connection
- Traffic volume and timing metadata

PC2/VPS network can see:

- Users connecting to `PC2_PUBLIC_IP_OR_HOST:443`
- Users connecting to `PC2_PUBLIC_IP_OR_HOST:8443`
- PC1-1 and PC1-2 SSH connections to `9011`
- Traffic volume and timing metadata

Final websites see:

- The selected v2rayN upstream exit IP
- Not PC2 directly, assuming the upstream proxy is working correctly

## Management Access

3x-ui panel:

```text
http://127.0.0.1:2053/edge-fdd87f2f261c2aecc51c2a/
```

Access command:

```powershell
ssh -N -L 2053:127.0.0.1:2053 -p 9011 -i "$env:USERPROFILE\.ssh\pc1_to_pc2_rssh_ed25519" root@PC2_PUBLIC_IP_OR_HOST
```

Panel public access:

```text
PC2_PUBLIC_IP_OR_HOST:2053 is not public; panel is localhost-only on PC2.
```

File sharing:

```text
https://PC2_PUBLIC_IP_OR_HOST:9443/
```

FileBrowser runs separately from Xray/3x-ui and serves files from `/srv/files`.

