# Glossary

Plain-English definitions of the words used throughout this guide. Each entry says what the thing is and where it shows up in *this* server.

---

## Docker basics

**Image**
A read-only template for an app: the program, its libraries and default settings, all packaged together. Downloaded from a registry such as Docker Hub (`gotson/komga`), GitHub (`ghcr.io/…`) or LinuxServer (`lscr.io/linuxserver/…`).

**Tag**
The label after the colon in an image name, for example `:latest`, `:1`, `:preview`. `:latest` just means "whatever the author published most recently", so it can change at any time.

**Digest**
The exact fingerprint of one image build: `image@sha256:d980…`. Unlike a tag, it can never change. CLU is pinned by digest so it never updates by surprise.

**Container**
A running copy of an image. It has its own filesystem, processes and (usually) network, but shares the NAS's Linux kernel. Containers are disposable: delete one and recreate it, and as long as its data lives in a volume, nothing is lost.

**Docker Compose / compose file**
A YAML file (`docker-compose.yaml`) describing a set of containers: their images, ports, folders and settings. `docker compose up -d` makes reality match the file.

**Stack (or project)**
One compose file and the containers it creates. On this server each stack has its own folder in `/volume1/docker/` (`servarr`, `dashboard`, `livetv`, …). `docker compose ls` lists them.

**Service**
One entry under `services:` in a compose file, for example `sonarr:`. Usually that means one container.

**`.env` file**
A file next to the compose file holding `NAME=value` lines. Compose replaces `${NAME}` in the compose file with those values. It's where every password lives, so it's **never committed**. Each stack has an `.env.example` with fake values to copy from.

**Volume**
Storage that survives when a container is deleted. There are two kinds:
- **Bind mount**: a real folder on the NAS mapped into the container: `./sonarr:/config` or `/volume1/Media:/Media`. You can browse it, back it up, edit files.
- **Named volume**: storage managed by Docker itself (`romm_db:`, `mytabs_data:`). It's not in `/volume1/docker`, so it needs a separate backup step ([13-operations](13-operations.md#exporting-named-volumes)). It's handy for avoiding UGOS ACL permission problems.

**`:ro`**
"Read-only" at the end of a mount. The container can read the folder but never change it.

**Restart policy**
What Docker does when a container stops. `unless-stopped`: restart it after crashes and reboots, unless you stopped it yourself. `always`: restart it even if you stopped it.

**`depends_on`**
Start order. `condition: service_healthy` waits until the other container's health check passes. `restart: true` restarts this container when that one restarts.

**Health check**
A small command Docker runs regularly inside a container (for example "can I load the web page?"). The result is shown as *healthy* or *unhealthy*. Health checks can be wrong; see glances in [14-troubleshooting](14-troubleshooting.md#health-check-false-negatives).

**deunhealth**
A helper container that restarts any container labelled `deunhealth.restart.on.unhealthy=true` when it turns unhealthy.

**Docker socket (`/var/run/docker.sock`)**
The control channel for Docker. Anything that can write to it can start, stop and inspect *every* container, which makes it effectively root on the NAS. That's why Homepage only gets a filtered, read-only **socket proxy**.

---

## Users and permissions

**PUID / PGID**
"Process User ID / Group ID". The numeric user and group a container should run as, so the files it creates belong to you. Find yours with `id <your-user>`. Most stacks here use `PUID=1000`, `PGID=100`.

**UID 0 / root**
The all-powerful user. A few containers run as root (`user: root` or `"0:0"`) to get around permission problems. That works, but it's less safe.

**ACL (Access Control List)**
Extra permission rules on top of normal Linux permissions. UGOS shared folders use them, which is why a folder can *look* open (`777`) from the host but be blocked inside a container.

---

## Networking

**IP address / LAN IP**
The NAS's address on your home network, for example `192.168.1.50`. Only works at home.

**Subnet**
A range of addresses, written like `192.168.1.0/24` (meaning `192.168.1.0`–`192.168.1.255`).

**Port**
A numbered "door" on an address. Each app's web UI listens on one: Sonarr `8989`, Plex `32400`. `ports: - 8989:8989` means "NAS port 8989 → container port 8989". The left number can differ (`6869:6868` for romarr).

**Bridge network**
A private virtual network Docker creates for containers. `servarrnetwork` (`172.39.0.0/24`) is the shared one here. Containers on the same bridge reach each other by **container name** (`http://prowlarr:9696`).

**Static IP (`ipv4_address`)**
A fixed address on a Docker network, for example `172.39.0.3` for Prowlarr, so other apps can always find it. The full list is in [02-networking](02-networking.md).

**Host network (`network_mode: host`)**
The container uses the NAS's own network directly, with no isolation and no port mapping. Plex and glances use it.

**`network_mode: service:gluetun`**
The container has **no network of its own** and shares gluetun's. All its traffic goes through the VPN, and its ports must be published on gluetun. If gluetun stops, these containers go offline, on purpose, so nothing leaks.

**`internal: true` network**
A Docker network with no route to the outside world. `dockerapi` is internal so only Homepage can reach the socket proxy.

**DNS**
The phone book that turns names (`plex.tv`, `my-nas`) into IP addresses.

**MTU / MSS**
The maximum packet size. VPNs add overhead, so it's lowered (`VPN_INTERFACE_MTU=1400`) to avoid fragmented, stalling connections.

---

## VPN and remote access

**VPN (Virtual Private Network)**
An encrypted tunnel. Two different VPNs are used here, for different jobs:
- **gluetun + ProtonVPN** for *outgoing* privacy: download traffic leaves through a VPN server, not your home IP.
- **Tailscale** for *your own* access to the NAS from anywhere.

**gluetun**
A container that connects to a commercial VPN and acts as the network for other containers. It has a built-in firewall (kill switch).

**Kill switch**
If the VPN drops, traffic is blocked instead of falling back to your home connection. gluetun's firewall does this.

**Port forwarding (VPN)**
The VPN provider opens one port on its server that leads back to you, so other peers can connect *in*. That makes torrents and Soulseek much faster. ProtonVPN gives a new random port on every reconnect, which is why `qbt-port-sync` exists.

**Port forwarding (router)**
Opening a port on your *home router* to the internet. **Not used here, on purpose.** See [12-remote-access](12-remote-access.md#7-why-nothing-is-port-forwarded).

**NAT-PMP**
The protocol gluetun uses to ask ProtonVPN for a forwarded port.

**UPnP**
A protocol that lets devices open router ports automatically. It should be **off** on the router and in qBittorrent.

**Tailnet**
Your private Tailscale network: all the devices signed into your Tailscale account.

**MagicDNS**
Tailscale's automatic names for every device on your tailnet: `my-nas`, or in full `my-nas.your-tailnet.ts.net`.

**Tailscale IP**
Every tailnet device gets an address in `100.64.0.0/10` (shown in this guide as `100.x.y.z`). It works from anywhere you're connected.

**Sidecar**
A helper container that adds a feature to another container. `tailscale-home` is a sidecar that gives the dashboard and Obsidian HTTPS addresses on the tailnet.

**`tailscale serve` / `serve.json`**
Tailscale's built-in reverse proxy with automatic HTTPS. `serve.json` lists which port goes to which app.

**Funnel**
A Tailscale feature that would publish a site on the *public* internet. **Disabled** here.

**Reverse proxy**
A server that receives web requests and forwards each to the right app, often adding HTTPS. Examples: `tailscale serve` (in use) and Nginx Proxy Manager (parked in `stacks/optional/proxy`).

**ACL (Tailscale)**
Rules in the Tailscale admin console deciding which device or user can reach which device and port.

---

## Media apps

**\*arr apps**
A family of apps with names ending in "-arr" that automate a media library. They watch for releases, send them to a download client, then rename and import the results. Here: **Sonarr** (TV), **Radarr** (movies), **Prowlarr** (indexers), **Bazarr** (subtitles), **Sportarr** (sports), **Romarr** (games), plus helpers like **Maintainerr** and **Agregarr**.

**Indexer**
A site or service that lists available releases. Prowlarr manages your indexers in one place and shares them with every \*arr.

**Download client**
The program that actually downloads: **qBittorrent** (torrents), **slskd** (Soulseek), **CLU** (comics), **Suwayomi** (manga).

**FlareSolverr**
A helper that gets past Cloudflare "checking your browser" pages for indexers.

**Seeding**
Continuing to upload a finished torrent to others. That's why a file stays in `Torrents/` even after it's imported into the library.

**Hardlink**
One file with two names (paths), taking up space only once. It's how a file can be both seeded from `Torrents/` and played from `Movies/`. Both paths must be on the same filesystem *and* the same container mount. See [14-troubleshooting](14-troubleshooting.md#imports-copy-instead-of-hardlink).

**Import**
When Sonarr or Radarr takes a finished download, renames it and puts it in the library folder (as a hardlink when possible).

**Root folder**
The library folder an \*arr app manages, for example `/Media/Movies`.

**Linkfarm**
A folder of symlinks recreating old paths, so apps whose databases remember those old paths keep working after a folder reorganisation (`servarr/linkfarm/`).

**Transcoding**
Converting video on the fly (Plex) or permanently (Tdarr) to another format, resolution or bitrate.

**Quick Sync / `/dev/dri`**
Intel's built-in hardware video encoder. `/dev/dri` is the device file passed into containers (Plex, Tdarr, Tvheadend, Dispatcharr) so they can use it.

**Plex Pass**
Plex's paid tier. Required for hardware transcoding and live TV/DVR.

**HDHomeRun (emulated)**
A brand of network TV tuner that Plex understands. **Antennas** pretends to be one so Plex can use Tvheadend's channels.

**IPTV / M3U / EPG**
Internet TV channel lists (M3U) and their programme guide (EPG). Dispatcharr manages these.

**CBZ / CBR**
Comic book archives: a ZIP or RAR full of page images. Komga reads them; CLU converts CBR to CBZ.

**ComicInfo.xml**
Metadata (series, issue number, writer…) stored inside a CBZ.

---

## Storage and hardware

**NAS**
Network Attached Storage: a small always-on computer full of disks. Here it's a UGREEN 4-bay unit running **UGOS** (UGREEN's Debian-based OS).

**Volume / pool (UGOS)**
UGOS combines disks into a **storage pool**, then makes a **volume** on it (`/volume1`), formatted as ext4 here.

**RAID 5**
Data plus parity spread across all disks, so **any one disk** can fail without data loss. With 4 × 20 TB you get about 55 TB usable. During a rebuild after a failure, a second failure (or an unreadable sector) loses the array. With very large disks that risk is real.

**Rebuild / resync**
Re-creating a replaced disk's data from parity. It takes more than a day on 20 TB drives and stresses the remaining disks.

**`/proc/mdstat`**
The Linux file showing RAID status. `[UUUU]` means all four disks are healthy; an `_` means a missing disk.

**SMART**
Self-monitoring built into every drive. Rising reallocated or pending sector counts warn of a failing disk.

**ext4 / Btrfs**
Filesystems. ext4 (used here) is simple and fast but has no snapshots. Btrfs supports snapshots and checksums.

**Snapshot**
An instant, read-only picture of a volume at one moment, useful for "undo". It's **not** a backup, because it lives on the same disks.

**Backup / 3-2-1**
A separate copy you can restore from. 3-2-1 means 3 copies, on 2 kinds of storage, with 1 off-site. See [13-operations](13-operations.md#backups).

**restic**
An encrypted, de-duplicating backup tool, used in the example backup script.

**Overlay / system partition**
UGOS's own small internal SSD partitions (`/overlay`, `/rootfs`). Don't store app data there; use `/volume1`.

---

## This repo

**Sanitised**
Every real IP, hostname, tailnet name, username, location and secret has been replaced with a placeholder (`192.168.1.50`, `100.x.y.z`, `my-nas.your-tailnet.ts.net`, `<your-user>`, `${VAR}`).

**`scripts/check-leaks.sh`**
Scans the repo for anything that looks identifying before you commit. It uses `scripts/denylist.local`, your private list of real values, which is never committed.
