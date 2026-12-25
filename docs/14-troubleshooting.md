# 14 · Troubleshooting

Start with the table: find your symptom, then jump to the section below it for detail. Almost every problem gets solved by one of three commands:

```bash
docker compose ps                 # is it running? healthy?
docker logs --tail=100 <name>     # what did it say before it broke?
docker inspect <name> | less      # mounts, network, env (careful: contains secrets)
```

---

## Symptom → cause → fix

| Symptom | Most likely cause | Fix |
|---|---|---|
| Container restarts every few seconds | Bad config, missing `.env` value, or permissions | `docker logs <name>`; see [Container won't start](#container-wont-start) |
| `variable is not set. Defaulting to a blank string` | `.env` missing or a variable left empty | `cp .env.example .env`, fill it in |
| `required variable … is missing a value` (`:?`) | The stack deliberately refuses to start without that secret | Add it to `.env` |
| App logs `Permission denied` / `EACCES` | PUID/PGID don't own the folder, or UGOS ACLs | [Permission denied](#permission-denied) |
| Sonarr/Radarr/qBittorrent/Komga page won't load | gluetun is down or unhealthy | [VPN'd app unreachable](#vpnd-app-unreachable) |
| New app inside gluetun is unreachable on its port | Port added to the app, not to **gluetun's** `ports:` | Add `- PORT:PORT` under `gluetun:` and run `up -d` |
| Everything inside gluetun is down after an update | gluetun was recreated and its dependents lost the network | `docker compose up -d` (recreates the dependents), or restart the stack |
| Torrents stuck at "Stalled", very slow | No working forwarded port | [Slow torrents](#slow-torrents) |
| Imports take ages and use double the space | Copy instead of hardlink | [Imports copy instead of hardlink](#imports-copy-instead-of-hardlink) |
| Dashboard shows *Host validation failed* | Hostname missing from `HOMEPAGE_ALLOWED_HOSTS` | [Homepage host validation](#homepage-host-validation-failed) |
| Dashboard widget shows "API Error" | Wrong API key, or the app is unreachable from Homepage | Check `HOMEPAGE_VAR_*` in `dashboard/.env`; VPN'd apps must use `http://gluetun:<port>` |
| Plex buffering, CPU at 100% | Not using hardware transcoding | [Plex hardware transcoding](#plex-no-hardware-transcoding) |
| `home.your-tailnet.ts.net` doesn't resolve | MagicDNS off, or the device isn't on the tailnet | [Tailscale names](#tailscale-name-not-resolving) |
| Downloads fail, databases "malformed", apps crash | **Disk full** | [Disk full](#disk-full) |
| `glances` always shows *unhealthy* | Health check looks at the wrong address | [False health checks](#health-check-false-negatives) |
| Container shows `Exited (137)` | Killed: out of memory, or `docker stop` timed out | `docker inspect <name> --format '{{.State.OOMKilled}}'`; raise `mem_limit` |
| `port is already allocated` | Another container or host service uses that port | `sudo ss -tlnp \| grep :PORT`, pick a free one (like romarr's `6869:6868`) |
| `network servarrnetwork not found` | `servarr` stack not started yet (it owns that network) | Start `servarr` first, then the other stacks |
| `Address already in use` for a static IP | Another container already took that `172.39.0.x` | Pick an unused IP; see [02-networking](02-networking.md) |
| Web UI loads but logins fail after an update | Breaking change in a `:latest` image | Roll back ([13-operations](13-operations.md#rolling-back)); pin the version |
| SSH asks for a password each time | Key not installed | `ssh-copy-id -p <ssh-port> <your-user>@my-nas`, then turn off password logins ([00](00-hardware-and-os.md#5-enable-ssh-key-only)) |

---

## Container won't start

```mermaid
flowchart TD
  A[Container not running] --> B{docker compose ps<br/>shows what?}
  B -->|"Exited (1)"| C[docker logs name<br/>read the last 30 lines]
  B -->|Restarting| C
  B -->|"Created / not listed"| D[A dependency isn't healthy<br/>e.g. gluetun]
  B -->|"Exited (137)"| E[Out of memory or killed]
  C --> F{Log says…}
  F -->|permission denied| G[PUID/PGID / ACLs ↓]
  F -->|variable not set| H[Fix .env]
  F -->|address in use| I[Port clash]
  F -->|database is locked / malformed| J[Disk full? Restore DB from backup]
  D --> K[docker logs gluetun]
```

Validate a compose file **before** starting it:

```bash
docker compose config -q && echo "compose file OK"
docker compose config | less        # shows the file with all ${VARS} filled in, so you can spot blanks
```

> `docker compose config` prints your secrets. Don't paste its output anywhere.

---

## Permission denied

Every LinuxServer-style container runs as the user given by `PUID`/`PGID`. That user must be able to read and write its folders.

1. Find your IDs on the NAS:
   ```bash
   id <your-user>
   # uid=1000(<your-user>) gid=10(admin) groups=10(admin),100(users),…
   ```
2. Check who owns the folder:
   ```bash
   ls -ln /volume1/docker/servarr/sonarr        # numbers, not names
   ```
3. Fix the ownership (only on *app config* folders, never blindly on all of `/volume1/Media`):
   ```bash
   sudo chown -R 1000:100 /volume1/docker/servarr/sonarr
   ```

### The UGOS ACL gotcha

UGOS shared folders use an **ACL layer** on top of normal Linux permissions. From the host, `ls` may show a folder as `777` (open to everyone), while a *non-root user inside a container* still sees mode `0000` and can't touch it. You'll find this documented in the stacks:

- `guitar/docker-compose.yaml`: MyTabs uses a **named volume** instead of a bind mount for exactly this reason.
- `servarr/docker-compose.yaml`: `qbt-port-sync` runs as `user: "0:0"` because uid 100 couldn't read `./gluetun`.

Workarounds, from best to worst:

| Option | When |
|---|---|
| Use a **named volume** (Docker storage, outside the ACL layer) | App data you never need to browse from the host |
| Set permissions in **UGOS → File Manager → folder → Properties → Permissions**, giving your user/group Read & Write | Shared media folders |
| Run the container as your own UID (`user: 1000:100`) | The image supports arbitrary users |
| Run as root (`user: root`) | Last resort. Several containers here do this (`tdarr`, `flaresolverr`, `qbit_manage`). Root in a container is still a risk if the app is compromised. |

---

## VPN'd app unreachable

Twelve apps use `network_mode: service:gluetun`. They have **no network of their own**, so if gluetun is down, they're unreachable.

```bash
docker ps --filter name=gluetun --format '{{.Status}}'     # Up … (healthy)?
docker logs --tail=50 gluetun
```

| gluetun log says | Meaning | Fix |
|---|---|---|
| `AUTH_FAILED` | Wrong OpenVPN username/password | Use the **OpenVPN/IKEv2** credentials from your VPN account, not your login. ProtonVPN needs `+pmp` on the username for port forwarding. |
| `no server found` | Filters too strict (`SERVER_COUNTRIES` + `PORT_FORWARD_ONLY`) | Widen the country list |
| `TLS handshake failed` / keeps reconnecting | Server problem or MTU issue | `docker compose restart gluetun`; the MTU/MSSFIX settings in the compose file already help |
| `healthcheck failed` | Tunnel up but no internet | `docker exec gluetun wget -qO- https://ipinfo.io/ip` should print a **VPN** IP, not your home IP |

If gluetun is healthy but one app still won't load:

1. Is the app's port in **gluetun's** `ports:` list? The apps themselves can't publish ports.
2. Is the app running? `docker compose ps sonarr`
3. From the NAS: `curl -I http://localhost:8989`. If that works, the problem is on the browser side (wrong IP, Tailscale off).
4. Apps talking to each other: inside gluetun they're all on `localhost` (qbt-port-sync uses `http://localhost:8080`). From *outside* gluetun, use `gluetun:<port>` or `172.39.0.2:<port>`.

> After gluetun restarts, its dependents sometimes keep a dead network namespace. `depends_on … restart: true` handles most cases, but if an app stays unreachable, run `docker compose up -d --force-recreate <app>`.

---

## Slow torrents

Fast torrenting needs **incoming connections**, which means a working forwarded port through the VPN.

```mermaid
sequenceDiagram
  participant P as ProtonVPN
  participant G as gluetun
  participant S as qbt-port-sync
  participant Q as qBittorrent
  P->>G: NAT-PMP: "your port is 51234"
  G->>G: write /gluetun/forwarded_port
  loop every 60 s
    S->>G: read forwarded_port
    S->>Q: GET preferences (listen_port)
    alt different
      S->>Q: setPreferences listen_port=51234
    end
  end
```

Check each link in the chain:

```bash
cat /volume1/docker/servarr/gluetun/forwarded_port     # a number?
docker logs --tail=20 qbt-port-sync                     # "synced qBittorrent listen_port X -> Y"?
docker logs gluetun 2>&1 | grep -i "port forward"
```

| Problem | Fix |
|---|---|
| `forwarded_port` missing or empty | The server doesn't support port forwarding. Keep `PORT_FORWARD_ONLY=on` and restart gluetun to get a new server. |
| qbt-port-sync logs "API unavailable" forever | qBittorrent requires a login for the API. In qBittorrent → *Options → Web UI*, tick **Bypass authentication for clients on localhost**. |
| Port synced but qBittorrent still shows a 🔥/red globe at the bottom | Normal for a few minutes after a change. If it stays, check *Options → Connection → Use UPnP* is **off**. |

---

## Imports copy instead of hardlink

A **hardlink** lets one file appear in two places, in `Torrents/` (for seeding) and in `Movies/` (for Plex), using the space only once. It only works when both paths are on the **same mount inside the container**.

- ✅ Sonarr and Radarr mount `/volume1/Media:/Media` **once** and use paths like `/Media/Torrents/…` and `/Media/Movies/…`.
- ❌ If Sonarr saw `/downloads` and `/tv` as two separate mounts, Linux would refuse to hardlink between them ("cross-device link") and Sonarr would fall back to copying.

Check:

```bash
# Same inode number = hardlink. Count >1 = hardlinked.
ls -li "/volume1/Media/Torrents/<some release>/<file>.mkv" "/volume1/Media/Movies/<Movie (Year)>/<file>.mkv"
```

Fix:

1. Sonarr/Radarr → *Settings → Media Management → Use Hardlinks instead of Copy* → **on**.
2. The download client's path (what qBittorrent reports, e.g. `/Media/Torrents`) must be the same path Sonarr sees. Otherwise add a *Remote Path Mapping* (Settings → Download Clients).
3. Don't add extra per-folder mounts to Sonarr/Radarr.

---

## Homepage host validation failed

Homepage only answers requests whose `Host:` header is on its allow-list.

```bash
# stacks/dashboard/.env (on the NAS)
LAN_IP=192.168.1.50
TS_IP=100.x.y.z
NAS_TS_NAME=my-nas.your-tailnet.ts.net
DASH_TS_NAME=home.your-tailnet.ts.net
```

Every combination you type in the browser must appear in `HOMEPAGE_ALLOWED_HOSTS`, **including the port** when you use one (`192.168.1.50:3000`). Then:

```bash
cd /volume1/docker/dashboard && docker compose up -d homepage
```

(`restart` isn't enough after changing environment variables, because `up -d` is what recreates the container.)

---

## Plex: no hardware transcoding

The NAS's Intel CPU has **Quick Sync**. For Plex to use it:

1. **Plex Pass** is required for hardware transcoding.
2. The device must be passed through: `devices: - /dev/dri:/dev/dri` is already in `stacks/plex/docker-compose.yaml`.
3. Check it's visible inside the container:
   ```bash
   docker exec plex ls -l /dev/dri        # expect card0 and renderD128
   ```
4. Plex → *Settings → Transcoder* → **Use hardware acceleration when available** → on.
5. Play something that needs a transcode, then check the Plex dashboard. It should say **(hw)** next to the stream.

If `/dev/dri` exists but Plex still uses the CPU: the container user must be able to open `renderD128`. Check `ls -ln /dev/dri` and add the device's group with `group_add: ["<gid>"]`. Tdarr, Dispatcharr and Tvheadend share the same iGPU; heavy Tdarr jobs can starve Plex, so schedule Tdarr for the night.

---

## Tailscale name not resolving

| Check | Command / place |
|---|---|
| Your device is connected | Tailscale app shows *Connected* |
| MagicDNS on | Admin console → DNS → MagicDNS |
| The NAS is online | `tailscale status` on your laptop lists `my-nas` without "offline" |
| Key not expired | Admin console → Machines → no "Expired" badge |
| Sidecar healthy | `docker ps --filter name=tailscale-home` → healthy |
| Your OS uses Tailscale DNS | macOS: `scutil --dns \| grep -A3 ts.net` (should list the Tailscale resolver) |

As a workaround, use the Tailscale IP directly (`http://100.x.y.z:3000`). See [12-remote-access](12-remote-access.md).

---

## Disk full

When `/volume1` hits 100%:

- qBittorrent pauses or errors every torrent ("No space left on device")
- Sonarr/Radarr/Plex **SQLite databases can corrupt** mid-write
- Postgres and MariaDB refuse to start
- Docker can't pull images or write logs, so containers fail in strange ways

What to do immediately:

```bash
df -h /volume1
docker compose -f /volume1/docker/servarr/docker-compose.yaml stop qbittorrent   # stop new writes
docker image prune -f && docker builder prune -f                                  # quick, safe wins
du -sh /volume1/Media/Torrents /volume1/Media/#recycle                            # empty the recycle bin in UGOS
```

Then free real space (see [13-operations → Disk space](13-operations.md#disk-space)) and keep at least **5–10% free**.

---

## Health check false negatives

A health check is a command Docker runs inside the container. If it fails, the container is marked *unhealthy*, and that can be wrong.

**glances** is the known case: its image's built-in check calls `localhost:61208`, but the compose file tells glances to listen only on `172.39.0.1`. So it's always "unhealthy" while working fine.

```bash
docker inspect glances --format '{{range .State.Health.Log}}{{.Output}}{{end}}' | tail -3
```

Fix: override the health check in the compose file:

```yaml
healthcheck:
  test: ["CMD-SHELL", "wget -qO- http://172.39.0.1:61208/api/4/cpu >/dev/null || exit 1"]
  interval: 60s
```

> Be careful with `deunhealth.restart.on.unhealthy=true` labels: a false-negative health check plus that label means endless restarts.

---

## Useful one-liners

```bash
# everything that isn't healthy/running
docker ps -a --format '{{.Names}}\t{{.Status}}' | grep -vE 'Up .*(healthy\)|[0-9] (seconds|minutes|hours|days|weeks|months))$'

# which stack does a container belong to?
docker inspect <name> --format '{{index .Config.Labels "com.docker.compose.project"}}'

# what's using a port on the NAS?
sudo ss -tlnp | grep ':8080 '

# public IP seen from inside the VPN (should NOT be your home IP)
docker exec gluetun wget -qO- https://ipinfo.io/ip

# restart every container in a stack that's unhealthy
docker ps --filter health=unhealthy --format '{{.Names}}' | xargs -r docker restart

# last 5 errors from every container
for c in $(docker ps --format '{{.Names}}'); do echo "== $c"; docker logs --tail=200 "$c" 2>&1 | grep -iE 'error|fatal' | tail -5; done

# biggest container logs
sudo du -h /var/lib/docker/containers/*/*-json.log 2>/dev/null | sort -rh | head

# RAID + space in one go
cat /proc/mdstat; df -h /volume1
```

---

## Further reading

- Docker health checks: https://docs.docker.com/reference/dockerfile/#healthcheck
- gluetun wiki (errors and providers): https://github.com/qdm12/gluetun-wiki
- TRaSH Guides on hardlinks: https://trash-guides.info/File-and-Folder-Structure/Hardlinks-and-Instant-Moves/
- Plex hardware transcoding: https://support.plex.tv/articles/115002178853
- Back to the start: [README](../README.md) · [Glossary](glossary.md)
