# 09 · Retro games

**What this does:** **RomM** is a self-hosted library for retro game ROMs. It scans your files, fetches box art and descriptions, and lets you play many systems right in the browser (EmulatorJS). **Romarr** works like Sonarr for games: it searches your Prowlarr indexers, sends downloads to qBittorrent, and files finished games where RomM can see them.

Compose file: [`stacks/retro-gaming/docker-compose.yaml`](../stacks/retro-gaming/docker-compose.yaml). Secrets go in `stacks/retro-gaming/.env` (copy from `.env.example`).

```mermaid
flowchart LR
    YOU["You"] --> RM["RomM<br/>:8089"]
    YOU --> RA["Romarr<br/>:6869"]
    RA -->|"search"| PR["Prowlarr<br/>172.39.0.3:9696"]
    RA -->|"send torrent<br/>host gluetun :8080"| QB["qBittorrent<br/>(inside gluetun)"]
    QB --> TOR[("/volume1/Media/Torrents")]
    TOR -->|"import"| RA
    RA -->|"files game"| ROMS[("/volume1/Media/Games/roms/&lt;platform&gt;")]
    ROMS --> RM
    RM <--> DB[("MariaDB<br/>romm-db")]
    RM -->|"metadata + art"| META(("IGDB · ScreenScraper<br/>SteamGridDB · Hasheous"))
```

## At a glance

| Container | Image | Web UI | Network | Data |
|---|---|---|---|---|
| `romm` | `rommapp/romm:latest` | `http://192.168.1.50:8089` | default + servarrnetwork (`172.39.0.30`) | `./romm/config`, `./romm/assets`, volumes `romm_resources`, `romm_redis_data` |
| `romm-db` | `mariadb:latest` | none (3306 internal only) | default | volume `romm_db` |
| `romarr` | `ghcr.io/blizzhacker/romarr:latest` | `http://192.168.1.50:6869` | servarrnetwork (`172.39.0.31`) | `./romarr/config` |

> **Why 6869?** Inside the container Romarr listens on 6868, but gluetun already publishes host port 6868 (left over from Profilarr). The mapping `6869:6868` means "host 6869 → container 6868".

> **Why does the database publish no port?** Only RomM needs MariaDB, and they share the stack's private `default` network. Leaving 3306 unpublished means nothing on your LAN can even attempt a login.

## Folder layout

RomM expects **one folder per platform**, named with RomM's platform slugs:

```
/volume1/Media/Games/
└── roms/
    ├── gba/
    │   └── Game Name (USA).gba
    ├── snes/
    ├── n64/
    ├── psx/
    │   └── Game Name (USA)/            ← multi-disc games: one folder per game
    │       ├── Game Name (Disc 1).chd
    │       └── Game Name (Disc 2).chd
    ├── nes/
    └── genesis/
```

The full slug list is at <https://docs.romm.app/latest/Platforms-and-Players/Supported-Platforms/>. A folder with the wrong name is silently ignored. That's the most common "RomM doesn't see my games" cause.

Romarr's `LIBRARY_PATH=/roms` points at the same `roms/` folder (mounted from `/volume1/Media/Games/roms`), so whatever Romarr files appears in RomM.

---

## Step-by-step setup

### 1. Generate secrets

Every `ROMM_*` secret should be long and random. On the NAS or your Mac:

```bash
openssl rand -hex 32   # run once per secret
```

Fill `stacks/retro-gaming/.env`:

```dotenv
ROMM_DB_PASSWORD=<openssl output 1>
ROMM_DB_ROOT_PASSWORD=<openssl output 2>
ROMM_AUTH_SECRET_KEY=<openssl output 3>
ROMARR_PASSWORD=<a password you'll type>
PROWLARR_API_KEY=<Prowlarr → Settings → General → API Key>
```

The `${VAR:?}` syntax in compose makes `docker compose up` **fail loudly** if one of these is empty, instead of starting with a blank password.

### 2. Get metadata provider keys (optional but recommended)

| Provider | What it gives | Where to get it | `.env` keys |
|---|---|---|---|
| **IGDB** (Twitch) | Titles, descriptions, release info | <https://dev.twitch.tv/console/apps> → *Register Your Application* → category "Application Integration", redirect `http://localhost` → copy Client ID, generate Secret | `IGDB_CLIENT_ID`, `IGDB_CLIENT_SECRET` |
| **ScreenScraper** | Box art, screenshots, videos | Free account at <https://www.screenscraper.fr> | `SCREENSCRAPER_USER`, `SCREENSCRAPER_PASSWORD` |
| **SteamGridDB** | Grid/cover art | <https://www.steamgriddb.com/profile/preferences/api> | `STEAMGRIDDB_API_KEY` |
| **Hasheous** | Matches ROMs by file hash, no key needed | built in | `HASHEOUS_API_ENABLED=true` (already set) |

### 3. Start RomM

```bash
cd /volume1/docker/retro-gaming
docker compose up -d romm-db romm
docker logs -f romm        # wait for "Application startup complete"
```

`depends_on: condition: service_healthy` makes RomM wait until MariaDB's health check passes, so a slow database start no longer crashes RomM.

### 4. First login

1. Open `http://192.168.1.50:8089` and create the **admin** user.
2. **Settings (⚙) → Library → Scan**: choose *New platforms* for a first scan, or *Complete rescan* after big changes.
3. Open a game. If it has a ▶ button, it plays in the browser.
4. **Settings → Users** → add a non-admin user for Romarr (`ROMM_USER` / `ROMM_PASS` in `.env`).

### 5. Start Romarr

> Romarr reads `ROMM_USER`, `ROMM_PASS`, `QBIT_USER` and `QBIT_PASS` **only on its first run**. Fill them in before the first `up`, or change them later in Romarr's own settings.

```bash
docker compose up -d romarr
```

Then in Romarr (`http://192.168.1.50:6869`):

1. **Settings → Indexers:** Prowlarr is pre-configured from `PROWLARR_URL` + `PROWLARR_API_KEY`. Click **Test**.
2. **Settings → Download clients → Add → qBittorrent:**
   - Host `gluetun`, port `8080`. qBittorrent has no network of its own; it lives in gluetun's, so you reach it by gluetun's name.
   - Username and password: your qBittorrent web UI login.
   - Category: `games`, which keeps game torrents separate for qbit_manage.
3. **Settings → Library:** kind `romm`, URL `http://romm:8080` (container-to-container on servarrnetwork), path `/roms`.

### 6. Make hardlinks/moves work

Romarr mounts `/volume1/Media/Torrents` at **`/Media/Torrents`**, the same path qBittorrent reports. When qBittorrent says "the file is at `/Media/Torrents/games/x.zip`", Romarr finds it at that exact path. If the paths don't match, imports fail with "file not found".

## How to check it works

```bash
docker ps --filter name=romm --filter name=romarr
docker inspect --format '{{.State.Health.Status}}' romm-db     # → healthy
docker exec romarr wget -qO- http://romm:8080/api/heartbeat | head -c 200
```

- In RomM: the platform count on the home screen matches your folders.
- In Romarr: **System → Status** shows Prowlarr, qBittorrent and RomM all green.

## Common problems

| Symptom | Cause | Fix |
|---|---|---|
| `docker compose up` says `required variable ROMM_DB_PASSWORD is missing` | `.env` not filled in | Fill `.env` (step 1) |
| RomM won't start, logs `Can't connect to MySQL` | DB still initialising, or wrong password | Wait for `romm-db` to be healthy; check that both passwords match |
| Changed `ROMM_DB_PASSWORD` and now nothing works | MariaDB only sets passwords on **first** init | Change it inside MariaDB, or wipe the `romm_db` volume (data loss) |
| A platform is missing in RomM | Folder name isn't a RomM slug | Rename the folder, then rescan |
| No cover art | Provider keys missing or wrong | Add IGDB/ScreenScraper keys and run *Complete rescan* |
| Romarr: qBittorrent test fails | Host set to an IP, or wrong login | Host `gluetun`, port `8080`; check the web UI login |
| Romarr imports fail "not found" | Torrents path mismatch | Keep `/volume1/Media/Torrents:/Media/Torrents` in both containers |
| Browser play button missing | That platform has no web core | Expected; download the ROM and use a local emulator |

`mariadb:latest` is risky: a major MariaDB upgrade can need a manual migration. Pin it (e.g. `mariadb:11.4`).

## Backups

The `romm_db` named volume holds your collection, users and play state. Dump it regularly:

```bash
docker exec romm-db sh -c 'mariadb-dump -u root -p"$MARIADB_ROOT_PASSWORD" romm' \
  | gzip > /volume1/docker/retro-gaming/backup-romm-$(date +%F).sql.gz
```

See [13 · Operations](13-operations.md) for the full backup plan.

## Further reading

- RomM docs: <https://docs.romm.app/>
- RomM supported platforms and folder names: <https://docs.romm.app/latest/Platforms-and-Players/Supported-Platforms/>
- Romarr: <https://github.com/blizzhacker/romarr>
- EmulatorJS (in-browser play): <https://emulatorjs.org/>
- MariaDB Docker image: <https://hub.docker.com/_/mariadb>
