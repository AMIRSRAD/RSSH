# RSSH Precautions

## Routing Reverse SSH Through v2rayN

Routing the PC1 reverse SSH tunnel through PC1's local v2rayN SOCKS can reduce what the PC1 network/ISP sees.

Current visibility from PC1 network:

```text
PC1 -> PC2 VPS:9011 SSH
PC1 -> selected v2rayN upstream proxy
```

With SSH routed through v2rayN:

```text
PC1 -> selected v2rayN upstream proxy
```

The SSH connection to PC2 is then carried inside the v2rayN upstream path.

## Benefits

- PC1 ISP no longer sees a direct SSH connection to `PC2_PUBLIC_IP_OR_HOST:9011`.
- PC1 ISP mainly sees the selected v2rayN upstream endpoint.
- The PC2 SSH tunnel blends into the existing encrypted proxy traffic.

## Compromises

### Bootstrap Dependency

The reverse tunnel depends on v2rayN being connected first.

```text
v2rayN down -> SSH tunnel cannot reach PC2 through proxy
```

The PC1 watchdog must wait for `127.0.0.1:10808` to work before starting SSH.

### More Latency

Direct SSH path:

```text
PC1 -> PC2 SSH
```

Proxied SSH path:

```text
PC1 -> v2rayN upstream -> PC2 SSH
```

This adds another network hop and can increase first-connect latency for users.

### More Dependence On Upstream Quality

If the selected v2rayN upstream config is unstable, both of these can fail:

```text
user internet egress
reverse SSH tunnel
```

With direct SSH, the tunnel and the upstream proxy are partially independent.

### PC2 Sees A Different SSH Source IP

PC2 may see SSH connections coming from the v2rayN upstream exit IP instead of PC1's real IP.

This is fine unless PC2 firewall rules are restricted to PC1's real source IP.

### Harder Debugging

When the tunnel fails, check all of these:

```text
v2rayN local SOCKS 127.0.0.1:10808
selected v2rayN upstream config
SSH to PC2 through SOCKS
PC2 sshd on port 9011
PC2 reverse SOCKS listener
```

### Loop Risk

Only the SSH client connection should be proxied through v2rayN.

Do not route v2rayN itself through the reverse tunnel. That would create a dependency loop.

## Recommended Safe Mode

Use proxied SSH as the primary path, with direct SSH as a fallback:

```text
Primary:  SSH -> v2rayN SOCKS 127.0.0.1:10808 -> PC2:9011
Fallback: SSH -> PC2:9011 direct
```

This gives cleaner PC1 ISP visibility most of the time while preserving recovery when v2rayN is down or unstable.

## Current Recommendation

Do not enable SSH-through-v2rayN until the PC1 app/watchdog supports:

- waiting for v2rayN health before starting SSH,
- retrying proxied SSH first,
- falling back to direct SSH if proxied SSH fails,
- logging which mode is currently active.

