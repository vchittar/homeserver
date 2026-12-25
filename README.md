# 🏠 homeserver

My home server, written down: every stack, why it's built the way it is, and step-by-step guides to set it up
from scratch. It's meant to be useful to future me, and to anyone getting started with a NAS, Docker and the
\*arr apps.

> **Privacy:** this repo contains no real addresses, names, hostnames, keys or locations. Everything
> machine-specific is a placeholder (`192.168.1.50`, `100.x.y.z`, `my-nas.your-tailnet.ts.net`) or comes
> from a git-ignored `.env`. Run [`scripts/check-leaks.sh`](scripts/check-leaks.sh) before every commit.

---

## What it does

| | |
|---|---|
| 🎬 **Watch** | Plex for movies, TV, anime and live TV, with requests (Seerr) and automatic collections |
| 🤖 **Automate** | Sonarr/Radarr find and organise media; Prowlarr manages indexers; Bazarr fetches subtitles |
| 🔒 **Download privately** | qBittorrent, Soulseek and friends run inside a VPN container (gluetun), so they can't leak |
| 📚 **Read** | Komga for comics and manga, fed by Comic Library Utilities and Suwayomi |
| 🎵 **Listen** | slskd + SoulSync for music discovery and downloads |
| 🕹️ **Play** | RomM retro-game library with Romarr to find games |
| 📝 **Notes** | Obsidian in the browser + self-hosted LiveSync to the phone |
| 📺 **Live TV** | Tvheadend + Antennas turn TV sources into a Plex DVR tuner |
| 🧭 **One front door** | A Homepage dashboard, reachable from anywhere over Tailscale, never exposed to the internet |

## Architecture

```mermaid
flowchart TB
    subgraph Internet
        VPN[(ProtonVPN)]
        Indexers[(Indexers & metadata APIs)]
        TS[(Tailscale coordination)]
    end

    subgraph Devices["Your devices (phone, laptop, TV)"]
        Browser[Browser / Plex app]
    end

    subgraph NAS["NAS — Docker on UGOS (Debian)"]
        direction TB
        subgraph Dash["dashboard stack"]
            Home[Homepage :3000]
            TSH[tailscale-home<br/>HTTPS sidecar]
            Stats[dash-stats]
            Proxy[socket-proxy<br/>read-only Docker API]
        end

        subgraph Servarr["servarr stack"]
            Gluetun{{gluetun<br/>VPN tunnel}}
            subgraph InVPN["inside gluetun's network"]
                QB[qBittorrent]
                Sonarr
                Radarr
                Bazarr
                SLSKD[slskd + SoulSync]
                CLU[CLU] 
                Komga
                Suwa[Suwayomi]
                FS[FlareSolverr]
            end
            Prowlarr
            Tdarr
            Maint[Maintainerr]
        end

        subgraph PlexStack["plex stack"]
            Plex
            Seerr
            Agg[Agregarr]
        end

        subgraph Other["other stacks"]
            LiveTV[livetv:<br/>Tvheadend · Antennas · Dispatcharr · Sportarr]
            Games[retro-gaming:<br/>RomM · Romarr]
            Notes[obsidian:<br/>Obsidian · CouchDB]
            Guitar[guitar:<br/>MyTabs · freetar]
        end

        Media[("/volume1/Media<br/>RAID 5 array")]
    end

    Browser -- "Tailscale (WireGuard)" --> TSH --> Home
    Browser --> Plex
    Home --> Proxy
    Stats --> Sonarr & Radarr & Plex
    Gluetun --- InVPN
    Gluetun == encrypted ==> VPN
    Prowlarr --> Indexers
    Prowlarr --> Sonarr & Radarr
    Sonarr & Radarr --> QB
    Seerr --> Sonarr & Radarr
    QB --> Media
    Sonarr & Radarr -- hardlink import --> Media
    Plex --> Media
    Komga --> Media
    TSH -.-> TS
```

## Service catalogue

| App | What it's for | Stack | Port | Behind VPN | Guide |
|---|---|---|---|:-:|---|
| **gluetun** | VPN tunnel for everything marked ✅ | servarr | — | — | [03](docs/03-vpn-gluetun.md) |
| qBittorrent | Torrent client | servarr | 8080 | ✅ | [04](docs/04-media-stack.md) |
| qbt-port-sync | Keeps qBittorrent's port = VPN's forwarded port | servarr | — | ✅ | [03](docs/03-vpn-gluetun.md) |
| qbit_manage | Tags and cleans up torrents | servarr | 8282 | ✅ | [04](docs/04-media-stack.md) |
| Prowlarr | Indexer manager | servarr | 9696 | ❌ | [04](docs/04-media-stack.md) |
| FlareSolverr | Gets indexers past Cloudflare | servarr | 8191 (internal) | ✅ | [04](docs/04-media-stack.md) |
| Sonarr | TV shows | servarr | 8989 | ✅ | [04](docs/04-media-stack.md) |
| Radarr | Movies | servarr | 7878 | ✅ | [04](docs/04-media-stack.md) |
| Bazarr | Subtitles | servarr | 6767 | ✅ | [04](docs/04-media-stack.md) |
| Tdarr | Transcoding and health checks (iGPU) | servarr | 8265 | ❌ | [05](docs/05-plex-and-requests.md) |
| Maintainerr | Library clean-up rules | servarr | 6246 | ❌ | [05](docs/05-plex-and-requests.md) |
| deunhealth | Restarts unhealthy containers | servarr | — | — | [03](docs/03-vpn-gluetun.md) |
| **Plex** | Media server | plex | 32400 | ❌ | [05](docs/05-plex-and-requests.md) |
| Seerr | Requests (Overseerr/Jellyseerr successor) | plex | 5055 | ❌ | [05](docs/05-plex-and-requests.md) |
| Agregarr | Plex collections | plex | 7171 | ❌ | [05](docs/05-plex-and-requests.md) |
| Tvheadend | TV sources and recording | livetv | 9981 | ❌ | [06](docs/06-live-tv.md) |
| Antennas | Shows Tvheadend to Plex as a tuner | livetv | 5004 | ❌ | [06](docs/06-live-tv.md) |
| Dispatcharr | IPTV / M3U / EPG management | livetv | 9191 | ❌ | [06](docs/06-live-tv.md) |
| Sportarr | Finds and records sports | livetv | 1867 | ❌ | [06](docs/06-live-tv.md) |
| **Komga** | Comics and manga reader | servarr | 25600 | ✅ | [07](docs/07-comics-and-manga.md) |
| CLU | Comic library manager / downloader | servarr | 5577 | ✅ | [07](docs/07-comics-and-manga.md) |
| Suwayomi | Manga sources → CBZ | servarr | 4567 | ✅ | [07](docs/07-comics-and-manga.md) |
| slskd | Soulseek client | servarr | 5030 | ✅ | [08](docs/08-music.md) |
| SoulSync | Music discovery on top of slskd | servarr | 8008 | ✅ | [08](docs/08-music.md) |
| RomM | Retro game library | retro-gaming | 8089 | ❌ | [09](docs/09-games.md) |
| Romarr | Finds games for RomM | retro-gaming | 6869 | ❌ | [09](docs/09-games.md) |
| **Homepage** | Dashboard / start page | dashboard | 3000 | ❌ | [10](docs/10-dashboard.md) |
| tailscale-home | Private HTTPS name for the dashboard | dashboard | 443/8443/8444 (tailnet) | — | [12](docs/12-remote-access.md) |
| dash-stats | Feeds the dashboard pages | dashboard | — | ❌ | [10](docs/10-dashboard.md) |
| glances | Live system stats | dashboard | 61208 (internal) | — | [10](docs/10-dashboard.md) |
| socket-proxy | Read-only Docker API for Homepage | dashboard | — | — | [10](docs/10-dashboard.md) |
| Obsidian | Notes app in the browser | obsidian | tailnet :8443 | — | [11](docs/11-apps.md) |
| CouchDB | Obsidian LiveSync server | obsidian | tailnet :8444 | — | [11](docs/11-apps.md) |
| MyTabs / freetar | Guitar tabs | guitar | 47777 / 22000 | ❌ | [11](docs/11-apps.md) |

## Guides

Start at the top if you're building from scratch.

| # | Guide | Covers |
|---|---|---|
| 00 | [Hardware & OS](docs/00-hardware-and-os.md) | The NAS, disks, RAID, UGOS, users, SSH |
| 01 | [Getting started](docs/01-getting-started.md) | Bare NAS → first running stack, folder layout, `.env` |
| 02 | [Networking](docs/02-networking.md) | Docker networks, static IPs, the ports map |
| 03 | [VPN with gluetun](docs/03-vpn-gluetun.md) | ProtonVPN, port forwarding, leak testing |
| 04 | [Media automation](docs/04-media-stack.md) | Prowlarr, Sonarr, Radarr, Bazarr, qBittorrent, hardlinks |
| 05 | [Plex & requests](docs/05-plex-and-requests.md) | Plex, Seerr, Agregarr, Maintainerr, Tdarr |
| 06 | [Live TV](docs/06-live-tv.md) | Tvheadend, Antennas, Dispatcharr, Sportarr |
| 07 | [Comics & manga](docs/07-comics-and-manga.md) | Komga, CLU, Suwayomi |
| 08 | [Music](docs/08-music.md) | slskd, SoulSync, Picard |
| 09 | [Games](docs/09-games.md) | RomM, Romarr |
| 10 | [Dashboard](docs/10-dashboard.md) | Homepage, socket-proxy, dash-stats, glances |
| 11 | [Other apps](docs/11-apps.md) | Obsidian + LiveSync, guitar tabs, your own apps |
| 12 | [Remote access](docs/12-remote-access.md) | Tailscale, serve, HTTPS, ACLs |
| 13 | [Operations](docs/13-operations.md) | Updates, backups, disk space, maintenance checklist |
| 14 | [Troubleshooting](docs/14-troubleshooting.md) | Symptom → cause → fix |
| — | [Glossary](docs/glossary.md) | Every term in plain English |

## Repo layout

```
homeserver/
├── README.md               ← you are here
├── docs/                   ← the guides
├── stacks/                 ← one folder per Docker Compose project (sanitised copies of the live files)
│   ├── servarr/            ← VPN + *arr + downloaders + comics + music
│   ├── plex/               ← Plex, Seerr, Agregarr   (called plex-docker/ on the NAS)
│   ├── dashboard/          ← Homepage + Tailscale sidecar + helpers
│   ├── livetv/             ← Tvheadend, Antennas, Dispatcharr, Sportarr
│   ├── retro-gaming/       ← RomM, Romarr
│   ├── obsidian/           ← Obsidian + CouchDB
│   ├── guitar/             ← MyTabs, freetar
│   └── optional/           ← parked stacks (Nginx Proxy Manager, Picard)
└── scripts/
    └── check-leaks.sh      ← run before committing: finds IPs, names, keys, tokens
```

Every stack folder has a `docker-compose.yaml` and a `.env.example`. On the NAS each lives at
`/volume1/docker/<stack>/`, with a real `.env` next to it.

## Quick start

```bash
# On the NAS, over SSH
mkdir -p /volume1/docker/servarr && cd /volume1/docker/servarr
# copy stacks/servarr/* here, then:
cp .env.example .env && nano .env          # fill in your values
docker compose up -d                       # start
docker compose ps                          # everything "running"/"healthy"?
```

The full walkthrough, including the order to bring stacks up in, is in
[docs/01-getting-started.md](docs/01-getting-started.md).

## Conventions

- **One folder per stack** under `/volume1/docker/`, with config folders next to the compose file (`./sonarr`, `./komga`…).
- **Secrets only in `.env`**, never in compose files. `.env` is git-ignored; `.env.example` documents every variable.
- **`servarrnetwork` (172.39.0.0/24)** is the shared bridge; containers that other stacks call have static IPs.
- **VPN-only apps** use `network_mode: service:gluetun` and publish their ports *on gluetun*.
- **Nothing is port-forwarded on the router.** Remote access is Tailscale only.
