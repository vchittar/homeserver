# 01 · Getting started

From a NAS with Docker installed to the full set of stacks running. If you've never used Docker Compose,
read the [glossary](glossary.md) entries for *container*, *image*, *volume* and *compose* first; it takes two
minutes.

## The order things come up in

Stacks depend on each other, so start them in this order:

```mermaid
flowchart LR
    A["1 · servarr<br/>creates servarrnetwork<br/>+ VPN + *arr"] --> B["2 · plex<br/>Plex, Seerr"]
    A --> C["3 · dashboard<br/>Homepage + Tailscale"]
    C --> D["4 · obsidian<br/>joins dashboard_frontend"]
    A --> E["5 · livetv"]
    A --> F["6 · retro-gaming"]
    G["guitar<br/>(independent)"]
```

- **servarr first**: it *creates* the `servarrnetwork` network that most other stacks join as `external: true`.
  If it doesn't exist yet, the others refuse to start with `network servarrnetwork declared as external, but could not be found`.
- **dashboard before obsidian**: obsidian joins `dashboard_frontend` so the Tailscale sidecar can reach it.
- **guitar** has no dependencies.

## Step 1 · Get the files onto the NAS

From your computer, copy a stack folder to the NAS (example: servarr):

```bash
# from the root of this repo, on your computer
scp -P <ssh-port> -r stacks/servarr <your-user>@192.168.1.50:/volume1/docker/
```

Or, on the NAS, clone this repo once and copy stacks out of it:

```bash
ssh nas
git clone git@github.com:<you>/homeserver.git ~/homeserver
cp -r ~/homeserver/stacks/servarr /volume1/docker/
```

> **Why copy rather than run straight from the clone?** The live folder fills up with app data (`./sonarr`,
> `./qbittorrent`…) and a real `.env`. Keeping it separate from the git clone means you can't accidentally
> commit either.

## Step 2 · Create the `.env`

Every stack has a `.env.example` listing every variable it needs, with comments.

```bash
cd /volume1/docker/servarr
cp .env.example .env
chmod 600 .env          # only your user can read it
nano .env
```

What a filled-in servarr `.env` looks like (with fake values):

```ini
PUID=1000
PGID=100
TZ=America/Chicago
LAN_SUBNET=192.168.1.0/24
LAN_IP=192.168.1.50
OPENVPN_USER=abc123XYZ+pmp
OPENVPN_PASSWORD=<your-openvpn-password>
FIREWALL_VPN_INPUT_PORTS=6881
```

How Compose uses it: any `${NAME}` in `docker-compose.yaml` is replaced with the value from `.env` **in the
same folder**. You can check the result without starting anything:

```bash
docker compose config | less        # shows the final file with all variables filled in
```

> `docker compose config` prints secrets in plain text. Don't paste its output anywhere.

## Step 3 · Create the folders

Compose creates missing bind-mount folders automatically, but **as root**, which leads to permission errors
later. Create them yourself first:

```bash
cd /volume1/docker/servarr
mkdir -p gluetun qbittorrent prowlarr sonarr radarr bazarr slskd soulsync/{config,logs,downloads,Staging} \
         clucomics/config komga suwayomi-server qbitmanage tdarr/{server,configs,logs} maintainerr

mkdir -p /volume1/Media/{Movies,"TV Shows",Anime,Animation,Music,Comics,Manga,Torrents,clu_downloads,Transcode}
```

## Step 4 · Start the stack

```bash
cd /volume1/docker/servarr
docker compose pull        # download images (first time takes a while)
docker compose up -d       # create and start everything in the background
docker compose ps          # check status
```

What good looks like:

```
NAME          IMAGE                                   STATUS
gluetun       qmcgaw/gluetun                          Up 2 minutes (healthy)
qbittorrent   lscr.io/linuxserver/qbittorrent:latest  Up 1 minute (healthy)
sonarr        lscr.io/linuxserver/sonarr:latest       Up 1 minute
...
```

Containers that use `network_mode: service:gluetun` **wait for gluetun to be healthy**, so they appear a minute
or two after it. That's normal.

If something isn't running:

```bash
docker compose logs -f gluetun          # follow one container's logs (Ctrl-C to stop)
docker compose logs --tail=50 sonarr    # last 50 lines
```

## Step 5 · First login to each app

Open each one at `http://192.168.1.50:<port>` (ports are in the [README](../README.md#service-catalogue)).
Most \*arr apps ask you to set up authentication on first visit. **Always choose "Forms (login page)" and set
a password.** Don't pick "Disabled for local addresses": then any device on
your network can open the app without logging in.

qBittorrent's first-run password is random and printed in its log:

```bash
docker logs qbittorrent 2>&1 | grep -i "temporary password"
```

Then follow the app-by-app guides:
[03 VPN](03-vpn-gluetun.md) → [04 Media automation](04-media-stack.md) → [05 Plex](05-plex-and-requests.md) → the rest.

## Step 6 · The other stacks

Repeat steps 1–4 for each stack, in the order above. Stack-specific notes:

| Stack | Before `up -d` |
|---|---|
| `plex` | Get a claim token from <https://plex.tv/claim> **right before** starting (it expires in 4 minutes) and put it in `.env` as `PLEX_CLAIM`. |
| `dashboard` | Fill API keys into `.env` *after* the \*arr apps are set up (each app: **Settings → General → API Key**). First start of `tailscale-home` needs a login. See [12](12-remote-access.md). |
| `livetv` | Create the Tvheadend users first (see [06](06-live-tv.md)); generate `ANTENNAS_UUID` with `uuidgen`. |
| `retro-gaming` | Generate secrets: `openssl rand -hex 32` for each password/secret. Fill Romarr's login vars **before** first start. |
| `obsidian` | Pick the CouchDB admin user/password and the sync passphrase; you'll type them into the phone plugin. |

## Everyday commands

| I want to… | Command (inside the stack's folder) |
|---|---|
| See what's running | `docker compose ps` |
| Start / apply changes | `docker compose up -d` |
| Stop everything in the stack | `docker compose down` (data in bind mounts is kept) |
| Restart one app | `docker compose restart sonarr` |
| Update all images and restart what changed | `docker compose pull && docker compose up -d` |
| Read logs | `docker compose logs -f <service>` |
| Open a shell inside a container | `docker exec -it sonarr bash` (or `sh`) |
| See resource use | `docker stats` |

> **`down` vs `stop`:** `stop` pauses containers; `down` removes them (and their networks). Neither deletes
> your bind-mounted data. **`down -v` deletes named volumes**, which for RomM means its database. Don't use `-v`
> unless you mean it.

## Making a change safely

1. Edit `docker-compose.yaml` or `.env`.
2. `docker compose config >/dev/null && echo OK` to catch typos before they take anything down.
3. `docker compose up -d`: Compose only recreates the containers whose config changed.
4. `docker compose ps` / `logs` to confirm.
5. Copy the change back into this repo (sanitised!), run `./scripts/check-leaks.sh`, commit.

> **Changing gluetun recreates everything behind it.** Any edit to the gluetun service (a port, an env var)
> restarts qBittorrent, Sonarr, Radarr, Komga and the rest. Batch those edits.

## Common problems

| Symptom | Cause | Fix |
|---|---|---|
| `network servarrnetwork ... could not be found` | servarr isn't up yet | Start servarr first |
| `variable is not set. Defaulting to a blank string` | Missing line in `.env` | Compare with `.env.example` |
| `required variable X is missing a value` | A `${X:?}` variable is empty | Fill it in `.env` |
| App starts then exits, log says *permission denied* | Folder owned by root, or UGOS ACLs | `sudo chown -R $PUID:$PGID ./app`, see [14](14-troubleshooting.md) |
| `port is already allocated` | Another container already publishes that host port | `docker ps --format '{{.Names}} {{.Ports}}' \| grep :<port>`, pick another host port (`6869:6868`) |
| VPN'd app doesn't open in the browser | Port published on the app instead of on gluetun | Move it to gluetun's `ports:`. See [03](03-vpn-gluetun.md) |

## Further reading

- Docker Compose docs: <https://docs.docker.com/compose/>
- LinuxServer.io image docs (PUID/PGID explained): <https://docs.linuxserver.io/general/understanding-puid-and-pgid/>
- TRaSH Guides (the community reference for \*arr setups): <https://trash-guides.info/>
