# 10 · Dashboard (Homepage)

**What this does:** [Homepage](https://gethomepage.dev) is the start page for the server: one tab with every app, live stats, and custom pages. It runs with four helpers: a **socket proxy** so it can safely see container status, a **Tailscale sidecar** that gives it a private HTTPS address, **dash-stats** (a tiny Python service that turns Plex/*arr APIs into simple lists), and **glances** for live CPU/RAM/disk graphs.

Compose file: [`stacks/dashboard/docker-compose.yaml`](../stacks/dashboard/docker-compose.yaml). Homepage's config: [`stacks/dashboard/config/`](../stacks/dashboard/config/).

```mermaid
flowchart LR
    YOU["You (browser)"] -->|"LAN :3000"| HP["homepage<br/>172.39.0.20"]
    YOU -->|"https://home.your-tailnet.ts.net"| TS["tailscale-home<br/>(sidecar)"]
    TS -->|"frontend network"| HP
    subgraph dockerapi["dockerapi network (internal: no internet, no LAN)"]
        SP["socket-proxy<br/>read-only, POST=0"]
    end
    HP --> SP
    SP -->|"/var/run/docker.sock :ro"| DOCKER[("Docker engine")]
    HP -->|"customapi"| DS["dash-stats<br/>172.39.0.22:8080"]
    DS -->|"API keys"| APPS["Plex · Sonarr · Radarr<br/>Prowlarr · Bazarr · Seerr"]
    HP -->|"172.39.0.1:61208"| GL["glances<br/>(host network)"]
```

## At a glance

| Container | Image | Port | Network | Config |
|---|---|---|---|---|
| `homepage` | `ghcr.io/gethomepage/homepage:latest` | `3000` (LAN) | frontend, dockerapi, servarrnetwork (`172.39.0.20`) | `./config`, `./life` |
| `socket-proxy` | `ghcr.io/tecnativa/docker-socket-proxy:latest` | none (2375 internal) | dockerapi only | none |
| `tailscale-home` | `tailscale/tailscale:latest` | tailnet 443/80/8443/8444 | frontend | `./tailscale-home/config/serve.json`, `./tailscale-home/state` |
| `dash-stats` | `python:3-alpine` | none (8080 internal) | servarrnetwork (`172.39.0.22`) | `./dash-stats/dash_stats.py` |
| `glances` | `nicolargo/glances:latest` | `172.39.0.1:61208` only | host | none |

## The three config files

All three live in `stacks/dashboard/config/` (on the NAS: `/volume1/docker/dashboard/config/`). Homepage reloads them automatically, so you don't need to restart after editing.

| File | Controls | Example |
|---|---|---|
| `settings.yaml` | Title, theme, layout, which group goes on which tab | `theme: dark`, `layout:` |
| `services.yaml` | The app tiles and their groups | `- Sonarr: { href: …, icon: sonarr.png }` |
| `widgets.yaml` | The top bar: greeting, CPU/RAM, search, clock, weather | `- resources: { cpu: true }` |

### `HOMEPAGE_VAR_` substitution: keeping secrets and addresses out of YAML

Homepage replaces `{{HOMEPAGE_VAR_SOMETHING}}` in any config file with the environment variable of the same name. The compose file loads them from `.env`:

```yaml
# services.yaml
- Sonarr:
    href: http://{{HOMEPAGE_VAR_HOST}}:8989
    widget:
      type: sonarr
      url: http://gluetun:8989
      key: {{HOMEPAGE_VAR_SONARR_KEY}}
```

```dotenv
# .env  (never committed)
HOMEPAGE_VAR_HOST=100.x.y.z
HOMEPAGE_VAR_SONARR_KEY=<sonarr api key>
```

So the YAML can live in git and the real values stay on the NAS.

> `href:` is the link **your browser** opens, so use an address you can reach (the Tailscale IP works both at home and away). `widget.url:` is what **Homepage's container** calls, so use container names on servarrnetwork (`http://prowlarr:9696`), or `http://gluetun:<port>` for anything inside the VPN.

### `HOMEPAGE_ALLOWED_HOSTS`

```yaml
- HOMEPAGE_ALLOWED_HOSTS=${LAN_IP}:3000,${TS_IP}:3000,${NAS_TS_NAME}:3000,${DASH_TS_NAME},home
```

Homepage rejects requests whose `Host:` header isn't on this list. That protects against DNS-rebinding attacks. **Every** address you type in the browser must be listed, including the port when it isn't 80/443. If you see **"Host validation failed"**, add the address you used.

---

## Why the socket proxy, and why an internal network

Homepage can show each container's status (running/stopped, healthy) by asking the Docker API. Giving it `/var/run/docker.sock` directly would be dangerous:

- The Docker API returns every container's **environment variables**, which hold your VPN password, API keys and database passwords.
- With write access to the socket, anyone who compromises Homepage effectively owns the NAS (they can start a privileged container).

So:

1. `socket-proxy` holds the socket **read-only** and only allows `CONTAINERS`, `INFO` and `EVENTS`, with `POST=0` (no start/stop/exec/create).
2. It sits **only** on the `dockerapi` network, marked `internal: true`. That network has no route to the internet or the LAN, and only Homepage joins it.

```yaml
networks:
  dockerapi:
    internal: true
```

Homepage then points at the proxy instead of the socket, using `server: nas` on each service. That `nas` server is defined in `config/docker.yaml`:

```yaml
nas:
  host: socket-proxy
  port: 2375
```

---

## Custom pages: the "life" iframes + dash-stats pattern

The Home/Life/News/Manage/System tabs aren't regular Homepage groups. Each tab is one full-width **iframe** that shows an HTML page from `./life` (mounted read-only at `/app/public/life`):

```yaml
- Home:
    - Home:
        widgets:
          - type: iframe
            src: /life/home.html
            classes: h-screen
          - type: customapi                # hidden; used as a data feed
            url: http://dash-stats:8080/home
```

`dash-stats` is a single Python file (`./dash-stats/dash_stats.py`). It calls the Plex and *arr APIs with the keys from `.env` and serves small JSON lists such as "recently added" or "downloads in progress" on `http://dash-stats:8080/<page>`. The HTML pages fetch those lists and draw them.

Why split it like this:

- **API keys never reach the browser.** Only dash-stats knows them, and the page just gets finished lists.
- **Pages are plain HTML/JS**, so you can make them look however you like without Homepage's widget limits.
- **One cheap container** does all the API calls and caching, instead of every browser tab hammering Sonarr.

### dash-stats hardening, explained

```yaml
user: ${PUID}:${PGID}                    # not root
read_only: true                          # the container's filesystem can't be written
cap_drop: [ALL]                          # no Linux capabilities (can't change owners, bind low ports, …)
security_opt: [no-new-privileges:true]   # setuid binaries can't regain root
volumes:
  - ./dash-stats:/app:ro                 # the code is read-only too
```

This container holds a lot of API keys, so if it were ever exploited, these flags leave the attacker almost nothing to work with. Apply the same flags to any small helper container you write.

---

## glances: live system stats

`glances` runs with `network_mode: host` and `pid: host` so it sees the **real** NAS network traffic and processes, not one container's. It's told to listen only on the servarrnetwork **gateway** address:

```yaml
- GLANCES_OPT=-w -B 172.39.0.1 -p 61208 …
```

`172.39.0.1` is the NAS's own address *on the Docker bridge*. Containers on servarrnetwork (Homepage, dash-stats) can reach it, but devices on your LAN cannot, because it isn't bound to `192.168.1.50`.

> ⚠ glances always shows **unhealthy**: the image's built-in health check calls `localhost:61208`, but glances only listens on `172.39.0.1`. glances works fine; the check is wrong. To silence it, override `healthcheck:` in the compose file so it tests `172.39.0.1:61208`.

Homepage widget:

```yaml
- Glances:
    widget:
      type: glances
      url: http://172.39.0.1:61208
      version: 4
      metric: cpu
```

---

## Worked example: adding a new app tile

Say you just started **Tautulli** on port 8181 and want it on the dashboard.

1. **Add the tile** to `config/services.yaml` under a group:

   ```yaml
   - Maintenance:
       - Tautulli:
           icon: tautulli.png                       # from https://github.com/homarr-labs/dashboard-icons
           href: http://{{HOMEPAGE_VAR_HOST}}:8181
           description: Plex watch stats
           server: nas                              # status dot via socket-proxy
           container: tautulli                      # must match container_name
           widget:
             type: tautulli
             url: http://{{HOMEPAGE_VAR_HOST}}:8181
             key: {{HOMEPAGE_VAR_TAUTULLI_KEY}}
   ```

2. **Add the secret** to `/volume1/docker/dashboard/.env`:

   ```dotenv
   HOMEPAGE_VAR_TAUTULLI_KEY=<Tautulli → Settings → Web Interface → API key>
   ```

   And add a blank line for it in `stacks/dashboard/.env.example` in this repo.

3. **Reload env vars.** Config files hot-reload, but new `.env` values need a recreate:

   ```bash
   cd /volume1/docker/dashboard && docker compose up -d homepage
   ```

4. **Check:** the tile appears with a green status dot and live numbers. If the widget shows "API Error", open `docker logs homepage`, which tells you exactly which call failed.

---

## Private HTTPS with the Tailscale sidecar

`tailscale-home` joins your tailnet as its own machine called **home** and serves:

| Address | Goes to |
|---|---|
| `https://home.your-tailnet.ts.net` (443) | Homepage |
| `https://home.your-tailnet.ts.net:8443` | Obsidian (see [11](11-apps.md)) |
| `https://home.your-tailnet.ts.net:8444` | Obsidian LiveSync / CouchDB |

That mapping is `tailscale-home/config/serve.json`. `${TS_CERT_DOMAIN}` is filled in by Tailscale with the sidecar's name, and the certificate is a real Let's Encrypt one. `"AllowFunnel": false` means it is **never** exposed to the public internet. Details in [12 · Remote access](12-remote-access.md).

First start: add `TS_AUTHKEY=tskey-auth-…` to the environment (from Tailscale admin → Settings → Keys), or run `docker logs tailscale-home` and open the login link. Remove the key afterwards; `./tailscale-home/state` remembers the device.

## How to check it works

```bash
cd /volume1/docker/dashboard && docker compose ps          # 5 containers
curl -s -o /dev/null -w "%{http_code}\n" http://192.168.1.50:3000          # 200
docker exec homepage wget -qO- http://socket-proxy:2375/containers/json | head -c 100   # JSON list
docker exec homepage wget -qO- -S --post-data='' http://socket-proxy:2375/containers/x/stop 2>&1 | grep 403   # writes blocked ✓
docker exec homepage wget -qO- http://dash-stats:8080/ok    # ok
```

## Common problems

| Symptom | Cause | Fix |
|---|---|---|
| "Host validation failed" | The address you typed isn't in `HOMEPAGE_ALLOWED_HOSTS` | Add it, then `docker compose up -d homepage` |
| Status dots grey / "unknown" | socket-proxy down, or `container:` name wrong | `docker ps \| grep socket-proxy`; match `container_name` |
| Widget "API Error" | Wrong URL from the container's point of view, or bad key | Use `http://gluetun:<port>` for VPN'd apps; check the key |
| `{{HOMEPAGE_VAR_X}}` shows literally | Variable missing from `.env`, or container not recreated | Add it and run `docker compose up -d homepage` |
| Custom tab blank | `./life/*.html` missing, or dash-stats down | `docker logs dash-stats`; check that the file exists |
| glances "unhealthy" | Health check targets localhost | Cosmetic; override the health check (see above) |
| `home.your-tailnet.ts.net` doesn't resolve | Sidecar not logged in, or MagicDNS off | `docker logs tailscale-home`; enable MagicDNS + HTTPS in the Tailscale admin |

All five images here use `:latest`.

## Further reading

- Homepage docs: <https://gethomepage.dev/configs/>
- Homepage Docker integration: <https://gethomepage.dev/configs/docker/>
- Service widgets list: <https://gethomepage.dev/widgets/>
- docker-socket-proxy: <https://github.com/Tecnativa/docker-socket-proxy>
- Tailscale sidecar examples (ScaleTail): <https://github.com/tailscale-dev/ScaleTail>
- Glances: <https://glances.readthedocs.io/>
- Dashboard icons: <https://github.com/homarr-labs/dashboard-icons>
