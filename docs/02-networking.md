# 02 · Networking

How the containers find each other, which ports are open where, and the three different ways a container can be
"on the network" in this setup. Most "it can't connect" problems come down to something on this page.

## The three ways a container connects

```mermaid
flowchart TB
    subgraph Host["NAS host network (192.168.1.50)"]
        Plex["Plex<br/>network_mode: host"]
        Glances["glances<br/>network_mode: host"]
        TSNAS["tailscale (NAS-level)<br/>network_mode: host"]

        subgraph Bridge["servarrnetwork · 172.39.0.0/24 (bridge)"]
            GW["172.39.0.1 gateway"]
            Gluetun["gluetun · .2"]
            Prowlarr["prowlarr · .3"]
            Tdarr["tdarr · .4"]
            Homepage["homepage · .20"]
            Romm["romm · .30"]

            subgraph NS["gluetun's network namespace (shared)"]
                QB[qbittorrent]
                Sonarr[sonarr]
                Radarr[radarr]
                Komga[komga]
            end
        end
    end
    Gluetun --- NS
```

| Mode | Compose | How others reach it | Used by |
|---|---|---|---|
| **Bridge network** (default) | `networks: [servarrnetwork]` | By **container name** (`http://prowlarr:9696`) from the same network; by `192.168.1.50:<published port>` from the LAN | Most containers |
| **Shared with gluetun** | `network_mode: service:gluetun` | By **gluetun's** name or IP (`http://gluetun:8989`); from *inside* the namespace, by `localhost` | Everything that must use the VPN |
| **Host network** | `network_mode: host` | Directly on the NAS's IP; no port mapping at all | Plex (for discovery/DLNA), glances, the NAS's Tailscale |

### Rule 1: names only work on a shared network

Docker runs a tiny DNS server for each user-defined network. On `servarrnetwork`, `prowlarr` resolves to
`172.39.0.3`. A container that isn't on that network can't resolve the name; it has to use an IP and a
published port.

### Rule 2: inside gluetun, everyone is `localhost`

Containers with `network_mode: service:gluetun` don't get their own IP. They **share gluetun's**: same
interfaces, same `localhost`, same ports. Consequences:

- From **Sonarr** to **qBittorrent**: `localhost:8080` (they're in the same namespace).
- From **Prowlarr** (on the bridge) to **Sonarr**: `http://gluetun:8989` or `http://172.39.0.2:8989`.
- Two apps inside gluetun **can't both listen on the same port**. That's why CLU's built-in FlareSolverr was
  moved to 8192: the standalone FlareSolverr already has 8191.
- Their web UIs must be published in **gluetun's** `ports:` list. A `ports:` block on the app itself is an error.

### Rule 3: host-network containers ignore `ports:`

With `network_mode: host`, the container listens directly on the NAS's interfaces. Any `ports:` mapping is
silently ignored.

## Networks in use

| Network | Created by | Type | Who's on it | Purpose |
|---|---|---|---|---|
| `servarrnetwork` | servarr | bridge, `172.39.0.0/24` | Almost everything | The shared backbone |
| `dashboard_frontend` | dashboard | bridge | homepage, tailscale-home, obsidian, obsidian-sync | Lets the Tailscale sidecar reach the web apps it publishes |
| `dashboard_dockerapi` | dashboard | **internal** bridge | homepage, socket-proxy | Isolates the Docker API: no internet, no other containers |
| `<stack>_default` | each stack | bridge | That stack only | e.g. `retro-gaming_default` connects RomM to MariaDB privately |
| `host` | Docker | — | plex, glances, NAS tailscale | See above |

`internal: true` means the network has no route out. socket-proxy can reach the Docker socket (a file on the
host) and nothing else, and only Homepage can reach socket-proxy.

### Why the subnet is fixed

```yaml
networks:
  servarrnetwork:
    name: servarrnetwork
    ipam:
      config:
        - subnet: 172.39.0.0/24
```

A fixed subnet allows **static IPs** (`ipv4_address:`). Other stacks and app settings point at these
addresses, so they must not change between restarts. It also makes gluetun's firewall rule
(`FIREWALL_OUTBOUND_SUBNETS=172.39.0.0/24,...`) predictable.

## Static IP plan (servarrnetwork)

| IP | Container | Stack |
|---|---|---|
| 172.39.0.1 | *gateway (host side)*: glances listens here | — |
| 172.39.0.2 | gluetun (and everything sharing it) | servarr |
| 172.39.0.3 | prowlarr | servarr |
| 172.39.0.4 | tdarr | servarr |
| 172.39.0.5 | maintainerr | servarr |
| 172.39.0.8 | *(reserved: ytdl-sub)* | servarr |
| 172.39.0.20 | homepage | dashboard |
| 172.39.0.22 | dash-stats | dashboard |
| 172.39.0.30 | romm | retro-gaming |
| 172.39.0.31 | romarr | retro-gaming |
| 172.39.0.40 | dispatcharr | livetv |
| 172.39.0.41 | tvheadend | livetv |
| 172.39.0.42 | antennas | livetv |
| 172.39.0.43 | sportarr | livetv |

Containers **without** an `ipv4_address` get a random free one. Pick new static addresses from an unused block
(e.g. `.50–.59` for the next stack) and add them to this table.

> **Why static IPs at all?** If a container with a static IP is stopped, Docker can hand its address to a new
> container that starts first. Then the original can't start (`Address already in use`). Giving the important
> ones fixed addresses, and keeping a table, prevents that.

## Port map (host ports on 192.168.1.50)

Ports published to the LAN. "via gluetun" means the port is listed on gluetun but serves an app inside it.

| Port | App | Published by | Notes |
|---|---|---|---|
| 1867 | Sportarr | livetv | |
| 3000 | Homepage | dashboard | Also on the tailnet via tailscale-home |
| 3517 | Personal web app | (own stack) | Tailnet use only |
| 4567 | Suwayomi | via gluetun | |
| 5004 | Antennas | livetv | Plex discovers it as an HDHomeRun |
| 5030 / 5031 | slskd | via gluetun | |
| 5055 | Seerr | plex | |
| 5577 | CLU | via gluetun | |
| 6246 | Maintainerr | servarr | |
| 6767 | Bazarr | via gluetun | |
| 6869 | Romarr | retro-gaming | 6868 is published by gluetun |
| 6881 | qBittorrent listen | via gluetun | Real port is the VPN's forwarded port |
| 7171 | Agregarr | plex | |
| 7878 | Radarr | via gluetun | |
| 8008 | SoulSync | via gluetun | |
| 8080 | qBittorrent UI | via gluetun | |
| 8089 | RomM | retro-gaming | container port 8080 |
| 8265 / 8266 | Tdarr | servarr | |
| 8282 | qbit_manage | via gluetun | |
| 8888 / 8889 | SoulSync OAuth callbacks | via gluetun | |
| 8989 | Sonarr | via gluetun | |
| 9191 | Dispatcharr | livetv | |
| 9696 | Prowlarr | servarr | |
| 9981 / 9982 | Tvheadend (web / HTSP) | livetv | |
| 22000 | freetar | guitar | |
| 25600 | Komga | via gluetun | |
| 32400 | Plex | plex (host network) | |
| 47777 | MyTabs | guitar | |
| 50300 | slskd Soulseek listen | via gluetun | |

**Not published at all** (reachable only from other containers or the tailnet): databases (Postgres, MariaDB,
CouchDB), socket-proxy, FlareSolverr (8191), glances (61208 on the bridge gateway), dash-stats, Obsidian
(tailnet `:8443`), CouchDB sync (tailnet `:8444`).

### Finding what uses a port

```bash
docker ps --format 'table {{.Names}}\t{{.Ports}}' | grep 8080
sudo ss -ltnp | grep :8080            # anything on the host, including non-Docker
```

### Choosing a port for a new app

1. Check the table above and `docker ps` for clashes.
2. If the app's default is taken, change only the **host** side: `6869:6868` means "host 6869 → container 6868".
3. If the app goes inside gluetun, add the port to **gluetun's** list, and remember that changing gluetun
   restarts everything behind it.
4. Add it to this table and to Homepage.

## Firewall and exposure

- **Router:** no port forwards. Nothing on the NAS is reachable from the internet. Remote access is through
  Tailscale only ([12 · Remote access](12-remote-access.md)).
- **LAN:** every published port is reachable by any device on the home network. Make sure each app has a login.
  Consider binding sensitive apps to the Tailscale IP only:

```yaml
    ports:
      - "100.x.y.z:8080:8080"     # only reachable over Tailscale
```

- **VPN kill-switch:** gluetun's firewall blocks all traffic from VPN'd containers except through the tunnel and
  to the subnets in `FIREWALL_OUTBOUND_SUBNETS` (Docker bridge, your LAN, Tailscale's `100.64.0.0/10`).

## How to check connectivity

```bash
# Can container A reach container B? (run from A)
docker exec homepage wget -qO- http://prowlarr:9696/ping
docker exec dash-stats wget -qO- http://gluetun:8989/ping

# What IP does a container have?
docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' prowlarr

# Who is on a network?
docker network inspect servarrnetwork --format '{{range .Containers}}{{.Name}} {{.IPv4Address}}{{"\n"}}{{end}}'
```

## Common problems

| Symptom | Cause | Fix |
|---|---|---|
| `Could not resolve host: sonarr` from Prowlarr | Sonarr lives inside gluetun and has no DNS name of its own | Use `gluetun:8989` |
| Sonarr can't reach qBittorrent at `gluetun:8080` | Both are inside gluetun | Use `localhost:8080` |
| `Address already in use` on start | Another container took its static IP | Give it a static address / check the IP table |
| `port is already allocated` | Host port clash | Change the host side of the mapping |
| App works on LAN IP but not by Tailscale IP | Container only reachable via host; Tailscale ACL | See [12](12-remote-access.md) |
| VPN'd containers can't reach the LAN | LAN subnet missing from `FIREWALL_OUTBOUND_SUBNETS` | Add it (as `LAN_SUBNET` in `.env`) |

## Further reading

- Docker networking overview: <https://docs.docker.com/engine/network/>
- `network_mode: service:` explained (gluetun wiki): <https://github.com/qdm12/gluetun-wiki/blob/main/setup/connect-a-container-to-gluetun.md>
