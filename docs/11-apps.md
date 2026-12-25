# 11 · Other apps: Obsidian, guitar tools, your own apps

**What this does:** Besides media, the NAS hosts a few personal tools. **Obsidian** runs as a full desktop app inside a browser tab. Its **LiveSync** database (CouchDB) keeps notes in sync with your phone. The **guitar stack** hosts a tab player (MyTabs) and an ad-free Ultimate Guitar front-end (freetar). The last section is a pattern for hosting your own small web apps safely.

Compose files: [`stacks/obsidian/`](../stacks/obsidian/docker-compose.yaml), [`stacks/guitar/`](../stacks/guitar/docker-compose.yaml).

```mermaid
flowchart LR
    subgraph TN["Your tailnet (private)"]
        PH["Phone<br/>Obsidian app + LiveSync"]
        LAP["Laptop browser"]
    end
    LAP -->|"https://home.your-tailnet.ts.net:8443"| TSH["tailscale-home<br/>(dashboard stack)"]
    PH -->|"https://home.your-tailnet.ts.net:8444"| TSH
    TSH -->|"dashboard_frontend network"| OB["obsidian<br/>:3001 (https)"]
    TSH --> CDB["obsidian-sync<br/>CouchDB :5984"]
    OB --> V[("./vaults")]
    CDB --> D[("./sync/data")]
    LAN["LAN browser"] -->|":47777"| MT["mytabs"]
    LAN -->|":22000"| FT["freetar"]
    FT -->|"scrapes"| UG(("ultimate-guitar.com"))
```

## At a glance

| Container | Image | Reached at | Network | Data |
|---|---|---|---|---|
| `obsidian` | `lscr.io/linuxserver/obsidian:latest` | `https://home.your-tailnet.ts.net:8443` | `dashboard_frontend` (no LAN port) | `./config`, `./vaults` |
| `obsidian-sync` | `couchdb:3` | `https://home.your-tailnet.ts.net:8444` | `dashboard_frontend` (no LAN port) | `./sync/data`, `./sync/config` |
| `mytabs` | `louislam/its-mytabs:1` | `http://192.168.1.50:47777` | default bridge | named volume `mytabs_data` |
| `freetar` | `kmille2/freetar:latest` | `http://192.168.1.50:22000` | default bridge | none |

---

## Obsidian in the browser

The linuxserver image runs the real Obsidian desktop app in a virtual desktop and streams it to your browser (KasmVNC). You get the full app, plugins included, from any computer without installing anything.

### Why there's no LAN port

```yaml
networks:
  - dashboard_frontend   # joins the dashboard stack's network
```

`obsidian` publishes **no** ports. The only way in is the `tailscale-home` sidecar (in the dashboard stack), which serves it on `:8443` with a real HTTPS certificate:

```json
"${TS_CERT_DOMAIN}:8443": { "Handlers": { "/": { "Proxy": "https+insecure://obsidian:3001" } } }
```

`https+insecure` means "the container speaks HTTPS with a self-signed cert, so don't verify it". That's fine, because the hop is inside Docker. Your browser still gets a valid certificate from Tailscale.

### Setup

1. Fill `stacks/obsidian/.env` (copy `.env.example`):

   ```dotenv
   OBSIDIAN_USER=<your-user>
   OBSIDIAN_PASS=<long password>      # protects the web desktop
   COUCHDB_USER=<admin name>
   COUCHDB_PASSWORD=<openssl rand -hex 24>
   SYNC_ENCRYPTION_PASSPHRASE=<a passphrase you'll also type on your phone>
   ```

   `${OBSIDIAN_USER:?set in .env}` stops compose from starting if a value is missing. You can never accidentally run it without a password.
2. The dashboard stack must already be running, because it creates `dashboard_frontend`:

   ```bash
   cd /volume1/docker/dashboard && docker compose up -d
   cd /volume1/docker/obsidian && docker compose up -d
   ```

3. Open `https://home.your-tailnet.ts.net:8443`, log in, and in Obsidian choose **Open folder as vault** → `/vaults/<YourVault>`.

### Resource limits

```yaml
shm_size: 1gb     # Chromium-based apps crash with Docker's default 64 MB /dev/shm
mem_limit: 2g     # a runaway plugin can't starve Plex
cpus: 2
```

---

## Obsidian LiveSync (phone ↔ NAS)

[Self-hosted LiveSync](https://github.com/vrtmrz/obsidian-livesync) is an Obsidian plugin that syncs a vault through a CouchDB database you own. It works like Obsidian Sync, but free and private.

### 1. Prepare CouchDB (once)

After `docker compose up -d`, CouchDB needs single-node setup and CORS so the mobile app can talk to it. From the NAS:

```bash
U=<COUCHDB_USER>; P=<COUCHDB_PASSWORD>
C="docker exec obsidian-sync curl -s -u $U:$P"
$C -X POST http://127.0.0.1:5984/_cluster_setup -H 'Content-Type: application/json' \
   -d '{"action":"enable_single_node","bind_address":"0.0.0.0","port":5984,"singlenode":true}'
for kv in "chttpd/require_valid_user true" "chttpd_auth/require_valid_user true" \
          "httpd/enable_cors true" "chttpd/enable_cors true" "chttpd/max_http_request_size 4294967296" \
          "couchdb/max_document_size 50000000" "cors/credentials true" \
          "cors/origins app://obsidian.md,capacitor://localhost,http://localhost"; do
  set -- $kv; $C -X PUT "http://127.0.0.1:5984/_node/_local/_config/$1" -d "\"$2\""; done
```

Settings are stored in `./sync/config` (`local.d`), so they survive restarts.

### 2. Desktop (the browser Obsidian, or your laptop)

1. **Settings → Community plugins → Browse** → install **Self-hosted LiveSync** → Enable.
2. Run the plugin's setup wizard → **Manual setup**:
   - URI: `https://home.your-tailnet.ts.net:8444`
   - Username / password: the CouchDB ones from `.env`
   - Database name: e.g. `vault` (it will be created)
   - **End-to-end encryption:** ON → passphrase = `SYNC_ENCRYPTION_PASSPHRASE`
3. **Test** → **Check database configuration** (fix anything it flags) → **Apply**.
4. Choose **LiveSync** mode and let the first upload finish.
5. In the plugin, **Copy setup URI** (it's encrypted with a passphrase you choose). That's the easy way to set up the phone.

### 3. Phone

1. Install **Tailscale** and log in, so the phone can reach `*.your-tailnet.ts.net`.
2. Install **Obsidian**, create an **empty** vault with the same name.
3. Install the **Self-hosted LiveSync** plugin → **Use the copied setup URI** → paste → enter the URI passphrase.
4. Pick **"Set up as a secondary device"** and let it download.

> **About the E2E passphrase:** notes are encrypted on each device *before* they reach CouchDB. Someone who got the database files would see gibberish. Lose the passphrase and the synced data can't be decrypted, so keep it in your password manager.

---

## Guitar stack

### MyTabs: a tab viewer and player

[It's MyTabs](https://github.com/louislam/its-mytabs) plays Guitar Pro (`.gp`, `.gpx`, `.gp5`) and MusicXML files with playback, a speed slider and loops. Open `http://192.168.1.50:47777` and upload tabs.

#### The named-volume workaround (and why)

```yaml
volumes:
  mytabs_data:
    driver: local
services:
  mytabs:
    volumes:
      - mytabs_data:/app/data      # NOT ./mytabs/data
```

The NAS's shared folders use an ACL layer on top of normal Linux permissions. From the host, `./mytabs/data` looked wide open (`777`). From inside MyTabs' container, its non-root user (uid 1993) saw the same folder as mode `0000` and couldn't write anything. A **named volume** lives in Docker's own storage area (`/volume1/@docker/volumes/…`), outside the shared-folder ACL layer, so the permission problem disappears.

**Rule of thumb:** if a container that runs as its own fixed uid gets `Permission denied` on a bind mount that "looks fine", try a named volume.

Back it up with:

```bash
docker run --rm -v guitar_mytabs_data:/d -v "$PWD":/b alpine tar czf /b/mytabs-$(date +%F).tgz -C /d .
```

### freetar: ad-free Ultimate Guitar

[freetar](https://github.com/kmille2/freetar) is an alternative front-end to ultimate-guitar.com: search, chords, transpose, no ads or tracking. Open `http://192.168.1.50:22000`.

It scrapes the site **from the NAS**, so ultimate-guitar sees your home IP. If you ever get rate-limited or blocked, route just this container through the VPN (`network_mode: service:gluetun` and publish 22000 on gluetun). The stack deliberately doesn't do that up front, to keep it simple.

---

## Pattern: hosting your own small app

When you build your own web app (an API, a tracker, a tool) and want it on the NAS, use this shape:

```yaml
name: myapp
services:
  db:
    image: postgres:17-bookworm          # pin the major version
    restart: unless-stopped
    environment:
      POSTGRES_USER: myapp
      POSTGRES_DB: myapp
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?set POSTGRES_PASSWORD in .env}
    volumes:
      - /volume1/docker/myapp/data/postgres:/var/lib/postgresql/data   # on the RAID array, not the system disk
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U myapp -d myapp"]
      interval: 10s
      retries: 10
    # NOTE: no "ports:". Only the app can reach the database.

  app:
    build: .
    restart: unless-stopped
    env_file: .env
    environment:
      DATABASE_URL: postgres://myapp:${POSTGRES_PASSWORD}@db:5432/myapp
    ports:
      - "3517:3000"            # pick a free host port: `ss -ltn | grep 3517` should print nothing
    depends_on:
      db:
        condition: service_healthy
```

Why each choice matters:

1. **No published database port.** The app reaches `db` by service name on the stack's private network. Nothing on the LAN can even try a password.
2. **`:?` required secrets** make a missing password a startup error, not a blank password.
3. **`condition: service_healthy`** means the app waits for Postgres to accept connections, so you get no crash loop on boot.
4. **Data on `/volume1`** keeps it on the redundant array, included in snapshots and backups.
5. **Reach it over Tailscale only.** The NAS isn't port-forwarded on your router, so `http://100.x.y.z:3517` works from your devices and nobody else's. Want HTTPS and a name? Add it to a Tailscale `serve` config ([12](12-remote-access.md)).
6. **Secrets in `.env`, generated on the NAS** (`openssl rand -hex 32`), never in git.

## How to check it works

```bash
docker ps --filter name=obsidian --filter name=mytabs --filter name=freetar
docker exec obsidian-sync curl -s -u <user>:<pass> http://127.0.0.1:5984/_up    # {"status":"ok"}
curl -s -o /dev/null -w "%{http_code}\n" http://192.168.1.50:47777            # 200
```

On the phone, the LiveSync status icon should be idle (💤) or syncing (⇅), not ⚠.

## Common problems

| Symptom | Cause | Fix |
|---|---|---|
| `network dashboard_frontend not found` | Dashboard stack not started yet | Start `dashboard` first |
| `:8443` gives "502 Bad Gateway" | obsidian container still booting, or stopped | `docker logs obsidian`; wait ~30 s |
| Obsidian tab crashes / white screen | `/dev/shm` too small | Keep `shm_size: 1gb` |
| LiveSync: "CORS error" or "Failed to fetch" | CouchDB CORS not configured | Run the setup block in step 1 |
| LiveSync: "Could not decrypt" | Passphrase differs between devices | Same `SYNC_ENCRYPTION_PASSPHRASE` everywhere |
| Phone can't reach `*.ts.net` | Tailscale off on the phone | Turn on the Tailscale VPN toggle |
| MyTabs `Permission denied` | Bind mount + NAS ACLs | Use the named volume (as configured) |
| freetar returns errors | Ultimate Guitar blocking/rate-limiting | Wait, or route freetar through gluetun |

`obsidian` and `freetar` use `:latest`, and `couchdb:3` floats within major version 3.

## Further reading

- linuxserver Obsidian image: <https://docs.linuxserver.io/images/docker-obsidian/>
- Self-hosted LiveSync: <https://github.com/vrtmrz/obsidian-livesync> · CouchDB setup: <https://github.com/vrtmrz/obsidian-livesync/blob/main/docs/setup_own_server.md>
- CouchDB Docker image: <https://hub.docker.com/_/couchdb>
- It's MyTabs: <https://github.com/louislam/its-mytabs>
- freetar: <https://github.com/kmille2/freetar>
- Tailscale serve: <https://tailscale.com/kb/1312/serve>
