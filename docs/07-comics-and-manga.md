# 07 · Comics and manga

**What this does:** Three apps turn a folder of CBZ/CBR files into a proper comics service. **CLU** (Comic Library Utilities) finds, downloads, renames and files issues. **Komga** is the reader you open in a browser or app, with reading lists and progress tracking. **Suwayomi** pulls manga from online sources and saves each chapter as a CBZ straight into the Manga library.

All three run inside the `servarr` stack and share gluetun's VPN network. Compose file: [`stacks/servarr/docker-compose.yaml`](../stacks/servarr/docker-compose.yaml).

```mermaid
flowchart LR
    subgraph VPN["gluetun network (VPN)"]
        CLU["CLU<br/>:5577"]
        SW["Suwayomi<br/>:4567"]
        KOM["Komga<br/>:25600"]
        FS["FlareSolverr<br/>:8191"]
    end
    NET(("Internet<br/>comic + manga sources")) -->|via VPN| CLU
    NET -->|via VPN| SW
    CLU -->|"built-in solver :8192"| CLU
    SW --> FS
    CLU -->|"files issues"| COMICS[("/volume1/Media/Comics")]
    SW -->|"CBZ chapters"| MANGA[("/volume1/Media/Manga")]
    COMICS --> KOM
    MANGA --> KOM
    KOM --> YOU["You<br/>browser · Komga apps · OPDS readers"]
```

## At a glance

| Container | Image | Web UI | Network | Config folder (on the NAS) |
|---|---|---|---|---|
| `clucomics` | `allaboutduncan/comic-utils-web@sha256:…` (pinned) | `http://192.168.1.50:5577` | gluetun | `/volume1/docker/servarr/clucomics/config` |
| `komga` | `gotson/komga:latest` | `http://192.168.1.50:25600` | gluetun | `/volume1/docker/servarr/komga` |
| `suwayomi-server` | `ghcr.io/suwayomi/suwayomi-server:preview` | `http://192.168.1.50:4567` | gluetun | `/volume1/docker/servarr/suwayomi-server` |
| `flaresolverr` | `ghcr.io/flaresolverr/flaresolverr:latest` | none (API on 8191) | gluetun | none |

> **Why are the ports on gluetun?** Containers with `network_mode: service:gluetun` have no network of their own, so their web UI ports are published in gluetun's `ports:` list. If you add a port to Komga's own block, compose will refuse to start it. See [03 · VPN (gluetun)](03-vpn-gluetun.md).

## Folder layout

```
/volume1/Media/
├── Comics/                      ← Komga library "Comics", CLU's /data
│   ├── Publisher/
│   │   └── Series Name (2016)/
│   │       ├── Series Name (2016) #001.cbz
│   │       └── Series Name (2016) #002.cbz
│   └── …
├── Manga/                       ← Komga library "Manga", Suwayomi downloads
│   └── Source Name/
│       └── Manga Title/
│           └── Chapter 1.cbz
├── clu_downloads/               ← CLU's working folder (/downloads)
└── cbl_readinglists/            ← optional: .cbl reading-order files
```

Komga treats **one folder = one series**. Keep each series in its own folder and name files with the issue number. Komga can then sort them without any metadata.

---

## Komga: the reader

### Setup

1. Start the stack: `cd /volume1/docker/servarr && docker compose up -d komga`
2. Open `http://192.168.1.50:25600`. The first visit asks you to **create the admin account**. Use a password manager, because this account can delete libraries.
3. **Add libraries:** ☰ menu → **Libraries** → **+** →
   - Name `Comics`, root folder `/volume1/Media/Comics`
   - Name `Manga`, root folder `/volume1/Media/Manga`

   Those paths are the paths *inside the container*. The compose file mounts them at the same path as on the host, so they look identical, which makes things simpler.
4. In each library's **Options** tab:
   - **Scan interval:** `Every 6 hours` is fine. CLU and Suwayomi also trigger scans.
   - **Import:** enable `ComicInfo.xml` metadata (series, number, summary, reading direction).
   - **Manga library only:** set **Default reading direction** to `Right to left`.
5. **Users:** ⚙ **Server settings** → **Users** → add a non-admin user for each reader. Restrict them to libraries if you want.

### Reading lists

Reading lists put issues from many series into one ordered list, such as an event crossover.

- Manually: select books → **Add to reading list**.
- From a `.cbl` file (the community "Comic Book Reading List" format): ☰ → **Reading lists** → **Import** → choose the file. Komga matches by series name and number, and reports anything it couldn't match.

> **Tip:** Komga stores reading lists in its database, not in your files. Back up `/volume1/docker/servarr/komga/` (see [13 · Operations](13-operations.md)).

### API access (for scripts and dashboards)

Use an **API key** instead of a password: avatar → **My account** → **API keys** → **Generate**. Send it as a header:

```bash
curl -s -H "X-API-Key: <your-komga-api-key>" \
  http://192.168.1.50:25600/api/v1/libraries | python3 -m json.tool
```

Never put the key in a compose file. Keep it in a `.env` file or a file outside the repo.

### The CORS variable

```yaml
- KOMGA_CORS_ALLOWEDORIGINS=http://${LAN_IP}:8085
```

Browsers block a web page on one address from calling an API on another unless the API allows it. This line lets a web reader hosted on port 8085 call Komga's API. If you never use a separate web reader, you can remove it.

### Reading on other devices

- **Browser:** the Komga web reader works on phones and tablets.
- **Apps:** Komga speaks **OPDS** at `http://192.168.1.50:25600/opds/v1.2/catalog`. Add that URL with your Komga login in Panels, Chunky, Tachiyomi forks (Komga extension) or KOReader.
- **Away from home:** use the Tailscale address, e.g. `http://100.x.y.z:25600`. See [12 · Remote access](12-remote-access.md).

---

## CLU: Comic Library Utilities

CLU is the "Sonarr for comics" of this setup. It tracks series you want, searches sources, downloads, renames to a consistent pattern, converts CBR → CBZ, writes `ComicInfo.xml`, and files everything into `/volume1/Media/Comics`.

### Mounts, and why

| Container path | Host path | Purpose |
|---|---|---|
| `/config` | `./clucomics/config` | CLU's database and settings |
| `/downloads` | `/volume1/Media/clu_downloads` | Incoming files before they're filed |
| `/data` | `/volume1/Media/Comics` | The library |
| `/volume1/Media/Manga` | same | Lets CLU tidy manga too |

### The pinned image digest

```yaml
image: allaboutduncan/comic-utils-web@sha256:d9804f71…
```

A tag like `:latest` or `:v7.5` can be moved by the developer. A **digest** (`@sha256:…`) names one exact build forever. CLU writes to your library, so an unexpected update could rename thousands of files. Pinning means `docker compose pull` and redeploys never change it silently.

**How to update CLU on purpose:**

```bash
cd /volume1/docker/servarr
# 1. Look at the release notes on GitHub first.
# 2. Pull the new tag and read its digest
docker pull allaboutduncan/comic-utils-web:v7.6
docker inspect --format '{{index .RepoDigests 0}}' allaboutduncan/comic-utils-web:v7.6
# 3. Back up CLU's config
tar czf ~/clu-config-$(date +%F).tgz clucomics/config
# 4. Paste the new @sha256:… into docker-compose.yaml, then
docker compose up -d clucomics
docker logs -f clucomics      # watch it start cleanly
```

To roll back, put the old digest back and run `docker compose up -d clucomics`.

### The built-in FlareSolverr on port 8192

Many comic sites sit behind Cloudflare's "checking your browser" page. FlareSolverr runs a headless browser to get past it. CLU ships its own copy, and the stack also has a standalone `flaresolverr` for Prowlarr.

Every container in gluetun's network shares **one localhost**, so two programs cannot both listen on 8191. The standalone one keeps 8191 and CLU's is moved:

```yaml
- FLARESOLVERR_PORT=8192
```

If CLU logs `Address already in use` on startup, this is the variable to check.

### First-time setup

1. Open `http://192.168.1.50:5577`.
2. **Settings → Library:** confirm the library root is `/data` and downloads go to `/downloads`.
3. **Settings → Naming:** choose a rename pattern and keep it. Changing it later renames everything.
4. Add a series, run a search, and check that the file lands in `Comics/<Publisher>/<Series (Year)>/`.
5. Let Komga scan (or click **Scan library files** in Komga) and open the new issue.

> **Automating beyond CLU:** you can build your own scripts against the CLU and Komga APIs, for example to find duplicates or keep reading lists tidy. If you do, make the scripts **read-only by default**, and make any delete step need an explicit flag plus a snapshot. A library is easy to damage and slow to rebuild.

---

## Suwayomi: manga sources

Suwayomi is a server version of the Tachiyomi/Mihon manga app. Its extensions can read hundreds of manga sites. It downloads chapters as CBZ, so Komga picks them up like any other book.

### Key settings in compose

```yaml
- EXTENSION_STORES=["https://raw.githubusercontent.com/…/index.min.json"]   # where extensions come from
- DOWNLOAD_AS_CBZ=true          # one .cbz per chapter (Komga-friendly)
- MAX_SOURCES_IN_PARALLEL=12
- FLARESOLVERR_ENABLED=true
- FLARESOLVERR_URL=http://0.0.0.0:8191   # the standalone flaresolverr, via the shared localhost
```

### ⚠ The mount-order gotcha

```yaml
volumes:
  - /volume1/Media/Manga:/home/suwayomi/.local/share/Tachidesk/downloads/Manga
  - /volume1/Media/Comics:/home/suwayomi/.local/share/Tachidesk/downloads/Comics
  - ./suwayomi-server:/home/suwayomi/.local/share/Tachidesk
```

The downloads folders sit **inside** the data folder. When one mount is nested inside another, Docker has to mount the parent first, or the parent can hide the children. Keep the lines in the order shown, and don't "tidy" them alphabetically. If downloads appear in `./suwayomi-server/downloads` instead of your library, this is why.

### Setup

1. Open `http://192.168.1.50:4567`.
2. **Browse → Extensions:** install the extensions for the sources you use (it reads the store set in `EXTENSION_STORES`).
3. **Browse → Sources:** search for a title → **Add to library**.
4. **Settings → Downloads:** enable *Download new chapters* if you want automatic downloads.
5. **Settings → Library:** set an update interval (e.g. every 12 h) to check for new chapters.
6. In Komga, the series appears under the `Manga` library after the next scan.

---

## How they fit together

1. **You decide what you want:** a series in CLU, or a manga in Suwayomi.
2. **They fetch it through the VPN.** Both are in gluetun's network, so sources never see your home IP.
3. **They file it** into `Comics/` or `Manga/` in a predictable layout.
4. **Komga scans and serves it** to every device, with progress synced.

## How to check it works

```bash
# All four containers up?
docker ps --filter name=clucomics --filter name=komga --filter name=suwayomi --filter name=flaresolverr

# Are they really behind the VPN? Should print the VPN's IP, not your home IP.
docker exec komga sh -c 'wget -qO- https://ipinfo.io/ip' 2>/dev/null || \
docker exec gluetun wget -qO- https://ipinfo.io/ip

# FlareSolverr alive?
docker exec gluetun wget -qO- http://127.0.0.1:8191 | head -c 200
```

In Komga: **Server settings → Libraries** should show both libraries with a recent "Last scan".

## Common problems

| Symptom | Cause | Fix |
|---|---|---|
| Komga / CLU / Suwayomi UI won't load | gluetun is down or unhealthy, so everything in its network has no network either | `docker logs gluetun`; fix the VPN first ([03](03-vpn-gluetun.md)) |
| New issues don't appear in Komga | Komga hasn't scanned yet | Library → ⋮ → **Scan library files** |
| Komga shows each issue as its own series | Issues aren't in one folder per series | Move files into `Series Name (Year)/` folders |
| Wrong issue order | Filenames lack a clear number | Rename to `#001` style, or add `ComicInfo.xml` |
| CLU: `Address already in use` | Two FlareSolverrs fighting over 8191 | Keep `FLARESOLVERR_PORT=8192` on CLU |
| Suwayomi downloads vanish | Mount order changed | Restore the order in compose, recreate the container |
| `Permission denied` writing to the library | PUID/PGID don't own the folder | `ls -ln /volume1/Media/Comics`; match `.env`'s PUID/PGID ([01](01-getting-started.md)) |
| Cloudflare errors on sources | FlareSolverr down or blocked | `docker restart flaresolverr`; try another source |

Images on `:latest` or `:preview` (Komga, Suwayomi, FlareSolverr) can change under you. Pin a version tag if you'd rather update only when you choose.

## Further reading

- Komga docs: <https://komga.org/docs/introduction>
- Komga OPDS and apps: <https://komga.org/docs/guides/opds>
- Comic Library Utilities: <https://github.com/allaboutduncan/comic-utils>
- Suwayomi server: <https://github.com/Suwayomi/Suwayomi-Server>
- FlareSolverr: <https://github.com/FlareSolverr/FlareSolverr>
- ComicInfo.xml schema: <https://anansi-project.github.io/docs/comicinfo/intro>
