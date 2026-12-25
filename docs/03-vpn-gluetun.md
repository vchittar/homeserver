# 03 · VPN with gluetun

> **What this does:** [gluetun](https://github.com/qdm12/gluetun) is a small VPN client in a container. Other containers can share its network, so all of their internet traffic goes through the VPN tunnel. If the tunnel drops, they have no internet at all, which is exactly what you want for torrent and Soulseek traffic.
>
> Compose file: [`stacks/servarr/docker-compose.yaml`](../stacks/servarr/docker-compose.yaml) (service `gluetun`, plus `qbt-port-sync` and `deunhealth`).

---

## The big picture

```mermaid
flowchart LR
    subgraph NAS["NAS (Docker)"]
        direction LR
        subgraph G["gluetun's network namespace<br/>(one shared 'localhost')"]
            GL[gluetun<br/>VPN client]
            QB[qBittorrent :8080]
            SO[Sonarr :8989]
            RA[Radarr :7878]
            BZ[Bazarr :6767]
            SL[slskd :5030]
            KO[Komga :25600]
            MORE[...CLU, Suwayomi,<br/>SoulSync, qbit_manage,<br/>FlareSolverr]
        end
        PS[qbt-port-sync] -. reads forwarded_port .-> GL
        PS -. sets listen port .-> QB
        PR[Prowlarr<br/>172.39.0.3] -->|http://gluetun:8989| GL
    end
    GL ==>|encrypted tunnel| VPN[(ProtonVPN<br/>P2P server)]
    VPN ==> NET((Internet))
    YOU[Your browser<br/>192.168.1.x] -->|192.168.1.50:8989| GL
```

**Key idea:** containers with `network_mode: service:gluetun` don't get their own network. They share gluetun's. That means:

1. Their traffic can only leave through the VPN interface (gluetun's firewall blocks everything else).
2. They all share **one `localhost`**. Inside that namespace, Sonarr reaches qBittorrent at `localhost:8080`.
3. They **cannot publish their own ports**. Every web UI port has to be listed under **gluetun's** `ports:`.

---

## At a glance

| Container | Image | Port(s) on the NAS | Network | Config folder |
|---|---|---|---|---|
| `gluetun` | `qmcgaw/gluetun` (`pull_policy: never`; pin a version, see below) | all VPN'd apps' UIs (see list) | `servarrnetwork` · `172.39.0.2` | `servarr/gluetun/` |
| `qbt-port-sync` | `curlimages/curl` | none | shares gluetun | script: `servarr/qbt-port-sync.sh` |
| `deunhealth` | `qmcgaw/deunhealth` | none | `none` | none (uses the Docker socket) |

Containers that ride on gluetun: `qbittorrent`, `qbt-port-sync`, `sonarr`, `radarr`, `bazarr`, `slskd`, `soulsync-webui`, `clucomics`, `komga`, `suwayomi-server`, `flaresolverr`, `qbit_manage`.

Containers that are **not** on the VPN (they're on the plain bridge): `prowlarr`, `tdarr`, `maintainerr`. Prowlarr's searches therefore come from your home IP; moving it behind gluetun avoids that.

---

## Why ProtonVPN + port forwarding?

Torrents and Soulseek work much better when other peers can connect **to** you. Behind a VPN you normally can't accept incoming connections, so you can only connect out, and many peers are unreachable to you.

ProtonVPN supports **NAT-PMP port forwarding** on its **P2P servers**. gluetun asks the server for a port, writes it to `/gluetun/forwarded_port`, and keeps the mapping alive. Two catches:

- The port is **random** and **changes on every reconnect**. gluetun opens whatever port it gets in its own
  firewall automatically; the missing piece is telling **qBittorrent** to listen on it. That's all `qbt-port-sync`
  does (via qBittorrent's Web API). `FIREWALL_VPN_INPUT_PORTS` and a `6881:6881` mapping play no part in it.
- It only works on P2P servers. That's why `PORT_FORWARD_ONLY=on` is set, along with a fairly wide `SERVER_COUNTRIES` list (more eligible servers means fewer days stuck on one bad node).

---

## Step-by-step setup

### 1. Get your ProtonVPN OpenVPN credentials

1. Log in at <https://account.protonvpn.com>.
2. Go to **Account → OpenVPN / IKEv2 username**.
3. Copy the **OpenVPN username** and **password**. These are *not* your normal login.
4. **Add `+pmp` to the end of the username.** This turns on port forwarding.

```text
abc123XYZ          ← what the website shows
abc123XYZ+pmp      ← what goes in .env
```

### 2. Fill in `.env`

```bash
cd /volume1/docker/servarr
cp .env.example .env
nano .env
```

```dotenv
OPENVPN_USER=abc123XYZ+pmp
OPENVPN_PASSWORD=<openvpn-password>
LAN_SUBNET=192.168.1.0/24     # your home network
FIREWALL_VPN_INPUT_PORTS=6881 # optional, not needed with port forwarding: gluetun opens the forwarded port itself
```

> 🔒 `.env` is git-ignored. Never paste its contents into an issue, a chat or a screenshot.

### 3. Understand the gluetun settings

| Setting | Value | Why |
|---|---|---|
| `VPN_SERVICE_PROVIDER` | `protonvpn` | Built-in provider profile (server list, port-forward method) |
| `VPN_TYPE` | `openvpn` | Proton's port forwarding is supported with OpenVPN in gluetun |
| `VPN_PORT_FORWARDING` | `on` | Ask the server for an inbound port |
| `VPN_PORT_FORWARDING_STATUS_FILE` | `/gluetun/forwarded_port` | Where the port number is written (read by qbt-port-sync) |
| `PORT_FORWARD_ONLY` | `on` | Only pick servers that support it (P2P servers) |
| `SERVER_COUNTRIES` | a list of P2P-friendly countries | More choice means more reliable reconnects |
| `FIREWALL_OUTBOUND_SUBNETS` | `172.39.0.0/24,${LAN_SUBNET},100.64.0.0/10` | Networks the VPN'd apps may reach **without** the tunnel: the Docker bridge, your LAN and Tailscale |
| `VPN_INTERFACE_MTU` / `OPENVPN_MSSFIX` | `1400` / `1300` | Prevent stalls from oversized packets |
| `DNS_*`, `DOT=off` | plain `1.1.1.1`, `8.8.8.8` | Fixed slow-start DNS timeouts. Queries still travel inside the tunnel |
| `HEALTH_VPN_DURATION_INITIAL` | `120s` | Give the tunnel time to connect before the health check restarts it |

#### `FIREWALL_OUTBOUND_SUBNETS` in plain English

gluetun's firewall blocks **everything** that isn't the VPN. Without this setting:

- Sonarr couldn't reach Prowlarr (on the Docker bridge, `172.39.0.0/24`).
- Sonarr couldn't reach Plex on your LAN (`192.168.1.0/24`).
- You couldn't open the UIs over Tailscale (`100.64.0.0/10`).

Only add **private** ranges here. Never add `0.0.0.0/0`.

### 4. The "ports live on gluetun" rule

When you add a new app behind the VPN, you do **two** things:

```yaml
  gluetun:
    ports:
      - 1234:1234        # ← 1. publish the new app's port HERE

  newapp:
    image: example/newapp
    network_mode: service:gluetun   # ← 2. join gluetun's network
    depends_on:
      gluetun:
        condition: service_healthy
        restart: true               # restart newapp whenever gluetun restarts
```

Then recreate gluetun so the port is published:

```bash
docker compose up -d gluetun newapp
```

> ⚠️ Recreating gluetun briefly disconnects **every** VPN'd app. Do it when nothing important is downloading.

When you **remove** an app, remove its port from gluetun too. Otherwise the host port stays reserved for an app that no longer exists.

### 5. How other containers reach a VPN'd app

| From… | To a VPN'd app (e.g. Sonarr) | Example |
|---|---|---|
| Another VPN'd app (same namespace) | `localhost:<port>` | Sonarr → qBittorrent: `localhost:8080` |
| A container on `servarrnetwork` | `gluetun:<port>` or `172.39.0.2:<port>` | Prowlarr → Sonarr: `http://gluetun:8989` |
| Your browser on the LAN | `192.168.1.50:<port>` | `http://192.168.1.50:8989` |
| Your phone over Tailscale | `100.x.y.z:<port>` | `http://100.x.y.z:8989` |

There is **no** hostname `sonarr` on the network. The container has no network identity of its own.

### 6. Start it

```bash
cd /volume1/docker/servarr
docker compose up -d gluetun
docker logs -f gluetun        # wait for "VPN is up" / "port forwarded is XXXXX"
```

What a healthy start looks like (trimmed):

```text
INFO [openvpn] Initialization Sequence Completed
INFO [ip getter] Public IP address is 185.x.x.x (Netherlands, ...)
INFO [port forwarding] port forwarded is 51413
INFO [healthcheck] healthy!
```

Then start everything else:

```bash
docker compose up -d
```

---

## qbt-port-sync, line by line

ProtonVPN gives a **new** port on each reconnect, and qBittorrent resets to `TORRENTING_PORT` on every restart. This script runs forever and fixes any mismatch within 60 seconds. File: [`stacks/servarr/qbt-port-sync.sh`](../stacks/servarr/qbt-port-sync.sh).

```sh
PORT_FILE="/gluetun/forwarded_port"   # gluetun writes the port here (mounted read-only)
QBT_URL="http://localhost:8080"       # works because this container shares gluetun's localhost
INTERVAL=60                           # check once a minute
```

```sh
actual_port() {
  curl -s --max-time 10 "$QBT_URL/api/v2/app/preferences" \
    | sed -n 's/.*"listen_port":\([0-9]*\).*/\1/p'
}
```
Asks qBittorrent's Web API for its settings and pulls out `listen_port`. This works without logging in because of the qBittorrent setting **Bypass authentication for clients on localhost** (see the next section).

```sh
port=$(cat "$PORT_FILE" | tr -d '[:space:]')
case "$port" in ''|*[!0-9]*) port="" ;; esac
```
Reads the file and throws away anything that isn't a number (for example a half-written file).

```sh
if [ "$actual" != "$port" ]; then
  curl -s --data "json={\"listen_port\":$port,\"random_port\":false,\"upnp\":false}" \
       "$QBT_URL/api/v2/app/setPreferences"
```
If they differ, it sets qBittorrent's port and turns off random ports and UPnP (both are pointless behind a VPN).

```sh
verified=$(actual_port)
[ "$verified" = "$port" ] && log "synced ..." || log "failed ..., will retry"
```
It reads the setting back to confirm it actually changed. If qBittorrent's API is down, it logs **once** (`api_down` flag) instead of spamming the log every minute.

### Required qBittorrent setting

**qBittorrent → Tools → Options → Web UI → Authentication**

- ✅ **Bypass authentication for clients on localhost**

Without this, every API call from the script gets `403 Forbidden`.

### Why `user: "0:0"`?

The curl image runs as uid 100 by default. The NAS's shared-folder permissions (ACLs) stop that user from reading `./gluetun/`, so the container runs as root. The folder is mounted read-only, which limits the risk.

---

## How to check it works

### 1. The VPN is up and healthy

```bash
docker ps --filter name=gluetun --format '{{.Names}}  {{.Status}}'
# gluetun  Up 3 hours (healthy)
```

### 2. Traffic really goes through the VPN (leak test)

```bash
# Public IP as seen from INSIDE the VPN namespace:
docker exec qbittorrent curl -s https://ifconfig.me ; echo

# Your real home public IP, from the NAS itself (outside the VPN):
curl -s https://ifconfig.me ; echo
```

**The two must be different.** The first should be a VPN server address. Compare them in your terminal, and **don't paste either one anywhere**: your home IP identifies your house.

### 3. Port forwarding is working

```bash
docker exec gluetun cat /gluetun/forwarded_port        # e.g. 51413
docker logs --tail 20 qbt-port-sync                    # "synced qBittorrent listen_port 6881 -> 51413"
```

In qBittorrent, the icon in the bottom status bar should be a green globe, not orange or red. **Tools → Options → Connection → Port used for incoming connections** should match the number in `forwarded_port`.

### 4. Kill-switch test (optional, but worth doing once)

```bash
docker stop gluetun
docker exec qbittorrent curl -s -m 5 https://ifconfig.me || echo "no network — good"
docker start gluetun
```

---

## Updating gluetun deliberately

The service has `pull_policy: never`, so `docker compose pull` and `up -d` **never** fetch a newer gluetun on their own. That is *not* a pin: a manual `docker pull qmcgaw/gluetun` still gets whatever is newest. For a real pin use a version tag (`qmcgaw/gluetun:v3.40.0`) or a digest (`qmcgaw/gluetun@sha256:…`). That's intentional: a new gluetun image means recreating gluetun **and all 12 containers that share it**.

When you *do* want to update:

```bash
cd /volume1/docker/servarr
# 1. Note what's running now (for rollback)
docker image inspect qmcgaw/gluetun --format '{{index .RepoDigests 0}}'

# 2. Pull the new image explicitly
docker pull qmcgaw/gluetun

# 3. Recreate gluetun + dependents in a quiet moment
docker compose up -d --force-recreate gluetun
docker compose up -d                      # brings dependents back on the new namespace

# 4. Verify (healthy, leak test, forwarded port) — see above
```

**Rollback:** set `image: qmcgaw/gluetun@sha256:<old digest>` and `docker compose up -d`.

> 💡 For any container that shares gluetun's network, always use `depends_on: … restart: true`. When gluetun is recreated, the old namespace disappears, and dependents without that line keep running with **no network at all** until restarted by hand.

---

## deunhealth: automatic restarts

Docker marks a container `unhealthy` when its health check fails, but **it does nothing about it**. [deunhealth](https://github.com/qdm12/deunhealth) watches for containers labelled:

```yaml
labels:
  - deunhealth.restart.on.unhealthy=true
```

and restarts them. Right now only **qBittorrent** has the label. Its health check calls the Web API every 60 s, and three failures in a row trigger a restart.

To add it to another container, give that container a `healthcheck:` and the label.

> ⚠️ deunhealth needs the Docker socket to restart containers, and socket access is effectively root on the NAS.
> Only use an image you trust, or put it behind a socket proxy that allows nothing but restarts.

---

## Common problems

| Symptom | Likely cause | Fix |
|---|---|---|
| gluetun keeps restarting, logs show `AUTH_FAILED` | Wrong OpenVPN credentials, or you used your normal Proton login | Use the **OpenVPN** username/password from the account page |
| `port forwarding: ... not supported` / no `forwarded_port` file | Username missing `+pmp`, or a non-P2P server | Add `+pmp`; keep `PORT_FORWARD_ONLY=on` |
| Always connects to the same flaky server | Too few eligible servers | Widen `SERVER_COUNTRIES` |
| A VPN'd UI won't load from the browser | Port not listed under gluetun's `ports:` | Add it to gluetun, `docker compose up -d gluetun` |
| Sonarr can't reach Prowlarr / Plex | Subnet missing from `FIREWALL_OUTBOUND_SUBNETS` | Add the bridge/LAN range, recreate gluetun |
| After a gluetun update, apps show "connection refused" everywhere | Dependents still attached to the old namespace | `docker compose up -d` (or restart them); make sure each has `restart: true` |
| qBittorrent globe is orange/red | Listen port ≠ forwarded port | Check `docker logs qbt-port-sync`; enable localhost auth bypass |
| `qbt-port-sync` logs `API unavailable` forever | qBittorrent is down or on a different port | `WEBUI_PORT` must be `8080` to match the script |
| gluetun is "unhealthy" but works | Health check pings `www.google.com`, which can fail on DNS hiccups | Usually self-heals (`HEALTH_RESTART_VPN=on`) |

---

## Further reading

- gluetun wiki: <https://github.com/qdm12/gluetun-wiki>
  - ProtonVPN setup: <https://github.com/qdm12/gluetun-wiki/blob/main/setup/providers/protonvpn.md>
  - Port forwarding: <https://github.com/qdm12/gluetun-wiki/blob/main/setup/advanced/vpn-port-forwarding.md>
  - Connecting other containers: <https://github.com/qdm12/gluetun-wiki/blob/main/setup/connect-a-container-to-gluetun.md>
- ProtonVPN port forwarding: <https://protonvpn.com/support/port-forwarding-manual-setup>
- qBittorrent Web API: <https://github.com/qbittorrent/qBittorrent/wiki/WebUI-API-(qBittorrent-4.1)>
- deunhealth: <https://github.com/qdm12/deunhealth>
- Next: [04 · Media stack](04-media-stack.md)
