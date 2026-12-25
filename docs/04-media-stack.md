# 04 · The media stack (Prowlarr, Sonarr, Radarr, Bazarr, qBittorrent)

> **What this does:** these apps find, download, rename and organise movies and TV shows for you. You ask for something (directly or through Seerr), Sonarr or Radarr searches indexers via Prowlarr, qBittorrent downloads it through the VPN, and the file is **hardlinked** into your library. That's instant and uses no extra disk space, and Plex picks it up.
>
> Compose file: [`stacks/servarr/docker-compose.yaml`](../stacks/servarr/docker-compose.yaml). VPN details: [03 · VPN with gluetun](03-vpn-gluetun.md).

---

## How a request flows

```mermaid
sequenceDiagram
    autonumber
    participant U as You / Seerr
    participant S as Sonarr / Radarr
    participant P as Prowlarr
    participant F as FlareSolverr
    participant Q as qBittorrent (VPN)
    participant D as /Media (disk)
    participant X as Plex
    U->>S: Add "Some Show"
    S->>P: Search all indexers
    P->>F: (Cloudflare-protected indexer?)
    F-->>P: solved page
    P-->>S: release list
    S->>S: Pick best match by quality profile
    S->>Q: Send torrent (category tv-sonarr)
    Q->>D: Download to /Media/Torrents/tv-sonarr/
    S->>D: Hardlink into /Media/TV Shows/Some Show/Season 01/
    S->>X: "Library updated" notification
    Note over Q,D: qbit_manage later removes the torrent after seeding goals —<br/>the library copy stays (it's a hardlink)
```

---

## At a glance

| Container | Image | UI port | Network | Config folder |
|---|---|---|---|---|
| `prowlarr` | `lscr.io/linuxserver/prowlarr` | 9696 | `servarrnetwork` · `172.39.0.3` (**not** VPN) | `servarr/prowlarr/` |
| `sonarr` | `lscr.io/linuxserver/sonarr` | 8989 (on gluetun) | gluetun | `servarr/sonarr/` |
| `radarr` | `lscr.io/linuxserver/radarr` | 7878 (on gluetun) | gluetun | `servarr/radarr/` |
| `bazarr` | `lscr.io/linuxserver/bazarr` | 6767 (on gluetun) | gluetun | `servarr/bazarr/` |
| `qbittorrent` | `lscr.io/linuxserver/qbittorrent` | 8080 (on gluetun) | gluetun | `servarr/qbittorrent/` |
| `qbit_manage` | `ghcr.io/stuffanthings/qbit_manage` | 8282 (on gluetun) | gluetun | `servarr/qbitmanage/` |
| `flaresolverr` | `ghcr.io/flaresolverr/flaresolverr` | 8191 (internal) | gluetun | none |

Open the UIs at `http://192.168.1.50:<port>` on the LAN, or `http://100.x.y.z:<port>` over Tailscale.

---

## Folder layout

Everything lives on one volume, under one parent folder:

```text
/volume1/Media/
├── Torrents/                ← qBittorrent downloads land here
│   ├── tv-sonarr/           ← category folders (set per download client)
│   ├── radarr/
│   └── ...
├── Movies/
├── TV Shows/
├── Anime/
├── Animation/
├── Animated Movies/
├── Anime Movies/
├── <Language> Movies/       ← one folder per extra language library
├── <Language> Shows/
├── Music/
├── Comics/                  ← see 07-comics-manga.md
├── Manga/
├── Games/                   ← see 09-games.md
└── Transcode/               ← Tdarr scratch space
```

Inside Sonarr, Radarr and Tdarr, the **whole** folder appears as `/Media`:

```yaml
volumes:
  - /volume1/Media:/Media
```

So the **root folders** you set in the apps are `/Media/Movies`, `/Media/TV Shows`, `/Media/Anime` and so on, and the download folder is `/Media/Torrents`.

---

## Why one `/Media` mount = hardlinks

A **hardlink** is a second name for the same file on disk. A 40 GB movie hardlinked into your library takes **0 extra bytes** and is created instantly. You can keep seeding from `Torrents/` while Plex plays from `Movies/`. When qbit_manage later deletes the torrent, the library copy survives, because the data is only freed when the *last* name is deleted.

Hardlinks have one strict rule: **both paths must be on the same filesystem.** Docker adds a trap here. Every bind mount (`-v host:container`) is treated as a **separate mount point** inside the container, even when both come from the same disk. Linking across two mount points fails with `EXDEV: cross-device link`, and Sonarr silently falls back to a **full copy** (slow, and doubles disk usage).

```text
❌ Two mounts — hardlink impossible, Sonarr copies:
   /volume1/Media/Torrents    → /downloads
   /volume1/Media/TV Shows    → /tv

✅ One mount — hardlink works:
   /volume1/Media             → /Media
   download: /Media/Torrents/...     library: /Media/TV Shows/...
```

> qBittorrent still uses the older per-folder mounts. That's fine: qBittorrent only *writes* downloads, and it's Sonarr/Radarr (which have the single `/Media` mount) that create the hardlinks. The rule is just that **the paths qBittorrent reports must exist at the same location inside Sonarr**, which they do (`/Media/Torrents/...`).

### Check that hardlinks are working

```bash
# A file with link count 2+ is hardlinked (number after the permissions):
ls -l "/volume1/Media/Movies/Some Movie (2020)/"
# -rw-r--r-- 2 <your-user> users 41G ...   ← "2" = hardlinked ✅

# Or find the twin by inode:
stat -c '%i %n' "/volume1/Media/Movies/Some Movie (2020)/"*.mkv
find /volume1/Media/Torrents -inum <inode-number>
```

### The "linkfarm" trick

Sonarr and Radarr used to have per-folder mounts like `/volume1/Media/TV Shows`, and their databases still store those **old** paths for every series and movie. Instead of re-importing everything, an extra **read-only** mount recreates the old paths with symlinks:

```yaml
- /volume1/Media:/Media                       # the real data (new path)
- ./linkfarm/sonarr:/volume1/Media:ro         # symlinks: /volume1/Media/TV Shows -> /Media/TV Shows
```

```bash
# What's inside the linkfarm (on the NAS):
ls -l /volume1/docker/servarr/linkfarm/sonarr/
# TV Shows -> /Media/TV Shows
# Anime    -> /Media/Anime
```

Old database paths resolve through the symlink to the same `/Media` mount, so hardlinks keep working. Over time you can move each series to its new root folder (**Series → Edit → Root Folder → `/Media/TV Shows`**, choosing *"No, I'll move the files myself"*), and once nothing references the old paths, delete the linkfarm.

---

## Step-by-step first-time setup

Do these **in order**, because each app needs the previous one's API key.

### 1. qBittorrent (port 8080)

1. First login: the temporary password is printed in the log.
   ```bash
   docker logs qbittorrent 2>&1 | grep -i "temporary password"
   ```
2. **Tools → Options → Web UI**
   - Set a real username and password.
   - ✅ **Bypass authentication for clients on localhost** (needed by qbt-port-sync and makes Sonarr setup easier).
3. **Tools → Options → Downloads**
   - **Default Save Path:** `/Media/Torrents`
   - ✅ **Keep incomplete torrents in:** `/Media/Torrents/incomplete`
   - **Default Torrent Management Mode:** `Automatic` (categories decide the folder)
4. **Tools → Options → Connection**
   - ❌ Untick **Use UPnP / NAT-PMP port forwarding from my router** (the VPN does this).
   - Leave the port alone; **qbt-port-sync** sets it.
5. **Tools → Options → BitTorrent**
   - Seeding limits: leave them **off** here and let qbit_manage handle cleanup.

### 2. Prowlarr (port 9696): indexers

Prowlarr is the one place where you add torrent sites ("indexers"). It pushes them to every *arr app automatically.

1. **Settings → General → Authentication:** set *Forms (Login Page)* with a username and password.
2. **Settings → Indexers → `+` → FlareSolverr** (only needed for Cloudflare-protected sites)
   - **Tags:** `flaresolverr`
   - **Host:** `http://172.39.0.2:8191`  ← FlareSolverr lives in gluetun's namespace, so use gluetun's IP
3. **Indexers → Add Indexer** → search for the site → fill in the login or API key if it needs one.
   - For a Cloudflare-protected site, add the tag `flaresolverr` to that indexer.
   - Click **Test**, then **Save**.
4. **Settings → Apps → `+` → Sonarr**
   - **Prowlarr Server:** `http://172.39.0.3:9696`
   - **Sonarr Server:** `http://gluetun:8989`   ← Sonarr has no network name of its own
   - **API Key:** from Sonarr → Settings → General
   - **Sync Level:** *Full Sync*
   - Repeat for **Radarr** (`http://gluetun:7878`).
5. **System → Tasks → Application Indexer Sync → ▶** to push indexers now.

### 3. Sonarr (port 8989): TV

1. **Settings → Media Management**
   - ✅ **Rename Episodes**
   - ✅ **Use Hardlinks instead of Copy** (under *Importing*, shown with **Show Advanced**)
   - **Root Folders → Add:** `/Media/TV Shows`, `/Media/Anime`, `/Media/Animation`, and any `/Media/<Language> Shows`
2. **Settings → Download Clients → `+` → qBittorrent**
   - **Host:** `localhost`   ← Sonarr shares gluetun's network with qBittorrent
   - **Port:** `8080`
   - **Username / Password:** the qBittorrent login (can be blank if localhost bypass is on)
   - **Category:** `tv-sonarr`
   - Click **Test**, then **Save**.
3. **Settings → Profiles:** start with the built-in **HD-1080p**, or import TRaSH Guides profiles (see Further reading).
4. **Settings → Connect → `+` → Plex Media Server**
   - **Host:** `192.168.1.50`, **Port:** `32400`. Plex is on host networking, so use the LAN IP. This is allowed by `FIREWALL_OUTBOUND_SUBNETS`.
   - Authenticate with Plex.tv, ✅ **Update Library**.
5. **Indexers:** nothing to do; Prowlarr already pushed them.

Example: adding a show.

```text
Series → Add New → search "Some Show" →
  Root Folder: /Media/TV Shows
  Monitor: All Episodes
  Quality Profile: HD-1080p
  Series Type: Standard   (use "Anime" for anime → absolute episode numbers)
  ✅ Start search for missing episodes
→ Add
```

### 4. Radarr (port 7878): movies

Same as Sonarr with these differences:

| Setting | Value |
|---|---|
| Root folders | `/Media/Movies`, `/Media/Anime Movies`, `/Media/Animated Movies`, `/Media/<Language> Movies` |
| Download client category | `radarr` |
| Plex connection | same as Sonarr |

### 5. Bazarr (port 6767): subtitles

1. **Settings → Sonarr:** ✅ Enabled · **Address:** `localhost` · **Port:** `8989` · API key.
2. **Settings → Radarr:** ✅ Enabled · **Address:** `localhost` · **Port:** `7878` · API key.
3. **Settings → Languages:** create a *Languages Profile* (e.g. English) → **Default Settings → ✅ Series / ✅ Movies** to apply it to new items.
4. **Settings → Providers:** add a few, e.g. OpenSubtitles.com (needs a free account), Podnapisi and Subscene alternatives.
5. **Path mappings:** not needed. Bazarr sees the same `/Media` paths (and old-style paths) as Sonarr and Radarr.

### 6. qbit_manage (port 8282): torrent housekeeping

[qbit_manage](https://github.com/StuffAnThings/qbit_manage) tags torrents by tracker, removes orphaned files, and deletes torrents once they hit seed goals. **Hardlinked library files are never touched.**

Minimal `config.yml` shape (in the config folder):

```yaml
qbt:
  host: "localhost:8080"     # shares gluetun's namespace
  user: ""                   # blank works with localhost bypass
  pass: ""

directory:
  root_dir: "/Media/Torrents/"

cat:
  tv-sonarr: "/Media/Torrents/tv-sonarr"
  radarr: "/Media/Torrents/radarr"

tracker:
  # One tag for a whole private-tracker family (several domains, one site rulebook)
  "tracker-a.example|tracker-b.example":
    tag: [PrivateTracker]

share_limits:
  # Only the private tracker is managed. Anything not matched by a group
  # (all public torrents) is left alone: no limits, no cleanup.
  PrivateRatio:
    priority: 1
    include_all_tags: [PrivateTracker]
    exclude_any_tags: [noHL]    # never clean up something not yet in the library
    max_ratio: 1.0              # the site's rule: reach 1.0 ...
    min_seeding_time: 15m
    cleanup: true               # ... then remove the torrent (library hardlink stays)
```

Run it in **dry-run** first (`--dry-run` / `dry_run: true` in the web UI), read the log, and only then let it delete.

> **Gotcha: share-limit groups are validated on every run.** A group with `min_seeding_time` larger than its
> `max_seeding_time` (e.g. `max_seeding_time: '-2'` = "use qBittorrent's global", which was 0) makes the
> *whole run* exit with `Config Error: min_seeding_time ... is greater than max_seeding_time`, so nothing
> gets tagged or cleaned. Check the log after any edit:
> `docker logs --tail 30 qbit_manage`.

> The config lives in `./qbitmanage` only. Never also mount `./qbittorrent` on `/config`: with two mounts on
> one path, the last one silently wins and qbit_manage writes into qBittorrent's folder.

### 7. FlareSolverr

Nothing to configure. It's a headless browser that answers Cloudflare "checking your browser" pages for Prowlarr. Prowlarr only uses it for indexers tagged `flaresolverr`.

---

## Quality profiles: the 60-second version

A **quality profile** is an ordered list of acceptable qualities plus a "cutoff" where Sonarr/Radarr stop upgrading.

```text
HD-1080p
  ✅ Bluray-1080p     ← highest priority
  ✅ WEB 1080p
  ✅ HDTV-1080p
  Cutoff: Bluray-1080p   (stop upgrading once we have this)
```

**Custom formats** (TRaSH Guides) add scoring on top, e.g. prefer x265 to save space, avoid low-quality release groups, or prefer a specific audio language. Start simple and add them later.

**Space tip:** your library is very large, and the volume is nearly full. Preferring x265/HEVC for TV and anime can cut new downloads by 30–50%.

---

## How to check it works

```bash
# All containers up?
docker ps --format '{{.Names}}\t{{.Status}}' | grep -E 'sonarr|radarr|prowlarr|bazarr|qbit|flare'

# Sonarr can reach qBittorrent (from inside the shared namespace):
docker exec sonarr curl -s -o /dev/null -w '%{http_code}\n' http://localhost:8080/api/v2/app/version   # 200

# Prowlarr can reach Sonarr through gluetun:
docker exec prowlarr curl -s -o /dev/null -w '%{http_code}\n' http://gluetun:8989/ping                  # 200
```

In the UIs:

- **Sonarr/Radarr → System → Status:** no red health warnings.
- **Activity → Queue:** a test download shows progress, then *Imported*.
- After import, `ls -l` on the library file shows link count **2** (hardlink).

---

## Common problems

| Symptom | Likely cause | Fix |
|---|---|---|
| Import is slow and disk usage doubles | Copy instead of hardlink (two mounts, or "Use Hardlinks" off) | Use the single `/Media` mount; enable **Use Hardlinks instead of Copy** |
| "Import failed: path does not exist" | Path qBittorrent reports doesn't exist in Sonarr | qBittorrent's save path must be `/Media/Torrents/...`, which Sonarr also sees |
| Sonarr can't connect to qBittorrent | Used `qbittorrent` or `gluetun` as host | Use **`localhost`**, port **8080** |
| Prowlarr can't add Sonarr | Used `sonarr:8989` | Use **`http://gluetun:8989`** |
| Indexer test fails with "Cloudflare" | No FlareSolverr tag | Add the `flaresolverr` tag to both the proxy and the indexer |
| Permission denied writing to `/Media` | PUID/PGID don't own the folder | `ls -ln /volume1/Media` and match PUID/PGID in `.env` |
| Bazarr finds no subtitles | No providers or no language profile on the item | Add providers; set a default profile; **Mass Edit** existing items |
| qbit_manage deleted something it shouldn't | Not run in dry-run first | Always dry-run; hardlinked library copies stay safe regardless |
| Prowlarr searches show your home IP to indexers | Prowlarr isn't on the VPN | Move it behind gluetun (`network_mode: service:gluetun`, publish 9696 on gluetun) |

---

## Further reading

- **TRaSH Guides** (the best reference for paths, hardlinks and quality profiles): <https://trash-guides.info/>
  - Hardlinks and instant moves: <https://trash-guides.info/File-and-Folder-Structure/Hardlinks-and-Instant-Moves/>
  - Docker folder structure: <https://trash-guides.info/File-and-Folder-Structure/How-to-set-up/Docker/>
- Servarr wiki (Sonarr, Radarr, Prowlarr): <https://wiki.servarr.com/>
- Bazarr wiki: <https://wiki.bazarr.media/>
- qbit_manage wiki: <https://github.com/StuffAnThings/qbit_manage/wiki>
- FlareSolverr: <https://github.com/FlareSolverr/FlareSolverr>
- linuxserver.io image docs (PUID/PGID explained): <https://docs.linuxserver.io/general/understanding-puid-and-pgid/>
- Previous: [03 · VPN](03-vpn-gluetun.md) · Next: [05 · Plex and requests](05-plex-and-requests.md)
