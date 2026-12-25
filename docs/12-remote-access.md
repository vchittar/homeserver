# 12 · Remote access with Tailscale

Everything on this server is private. Nothing is port-forwarded on the home router, and no app is published on the public internet. When you're away from home, you reach the server through **Tailscale**, a private WireGuard network ("tailnet") made up of your own devices.

This guide covers:

- The two ways Tailscale runs on the NAS (a NAS-level container, and a per-app sidecar)
- A line-by-line walk through `serve.json`, the file that gives the dashboard an HTTPS address
- MagicDNS names, HTTPS certificates, and why Funnel is turned off
- Access control lists (ACLs), with an example policy
- Setting up a phone or laptop
- When you would use the parked Nginx Proxy Manager instead

---

## The big picture

```mermaid
flowchart LR
  subgraph Internet
    phone["📱 Phone (Tailscale app)"]
    laptop["💻 Laptop (Tailscale app)"]
    coord["Tailscale coordination server<br/>(only swaps keys, never sees traffic)"]
  end

  subgraph Home["Home network 192.168.1.0/24"]
    router["Router<br/>NO port forwards"]
    subgraph NAS["NAS"]
      tsnas["tailscale container<br/>(host network)<br/>my-nas.your-tailnet.ts.net<br/>100.x.y.z"]
      tshome["tailscale-home sidecar<br/>home.your-tailnet.ts.net"]
      homepage["Homepage :3000"]
      obsidian["Obsidian :3001"]
      couch["CouchDB :5984"]
      apps["Sonarr, Radarr, Plex, Komga…<br/>(LAN ports)"]
    end
  end

  phone <-. "WireGuard (encrypted, peer-to-peer)" .-> tsnas
  laptop <-. WireGuard .-> tshome
  phone -. keys .- coord
  tsnas -. keys .- coord
  tsnas --> apps
  tshome --> homepage
  tshome --> obsidian
  tshome --> couch
```

Key ideas:

1. **The router has no port forwards.** Tailscale punches out from inside your network, so nothing has to listen on your public IP address. That's the main reason the setup is safe.
2. **Traffic is end-to-end encrypted.** The Tailscale coordination server only exchanges public keys. It never sees your traffic.
3. **Two Tailscale "machines" live on the NAS:**
   - `my-nas` covers the whole NAS. Any app port that's open on the LAN is also reachable at `100.x.y.z:<port>` from your devices.
   - `home` is a small sidecar that gives a few apps a **friendly HTTPS address** (`https://home.your-tailnet.ts.net`).

---

## 1. NAS-level Tailscale (host network)

This is a plain `tailscale/tailscale` container running with `network_mode: host`. On the NAS it lives in `/volume1/docker/tailscale/`, and the only thing in that folder is a `state/` directory.

Because it uses the host's network, Tailscale behaves as if it were installed directly on the NAS:

| You type (from any device on the tailnet) | Goes to |
|---|---|
| `http://100.x.y.z:8989` | Sonarr (published by gluetun) |
| `http://100.x.y.z:32400/web` | Plex |
| `http://my-nas.your-tailnet.ts.net:5055` | Seerr |
| `ssh -p <ssh-port> <your-user>@my-nas` | SSH to the NAS |

### Setting it up from scratch

A minimal compose file:

```yaml
# /volume1/docker/tailscale/docker-compose.yaml
services:
  tailscale:
    image: tailscale/tailscale:latest
    container_name: tailscale
    hostname: my-nas
    network_mode: host
    cap_add: [NET_ADMIN, NET_RAW]
    devices: [/dev/net/tun:/dev/net/tun]
    environment:
      - TS_STATE_DIR=/var/lib/tailscale
      - TS_USERSPACE=false
      # First run only — remove afterwards:
      # - TS_AUTHKEY=<auth-key-from-admin-console>
    volumes:
      - ./state:/var/lib/tailscale
    restart: unless-stopped
```

1. Generate an auth key in the Tailscale admin console under **Settings → Keys → Generate auth key**. Make it *reusable: off* and *ephemeral: off*.
2. Put the key in `TS_AUTHKEY`, then run `docker compose up -d`.
3. Check that the NAS appears in the admin console under **Machines**.
4. **Remove `TS_AUTHKEY`** from the file. The identity is now saved in `./state`.
5. In the admin console, open the machine's **⋯** menu and choose **Disable key expiry**. Otherwise the NAS drops off the tailnet every 180 days.

> ⚠ `./state` *is* the machine's identity. Back it up (see [13-operations](13-operations.md)) and never commit it. The repo's `.gitignore` already excludes `**/state/`.

> Run it from a compose file like the one above rather than a one-off `docker run`, so it can be updated and
> recreated the same way as everything else.

---

## 2. The `tailscale-home` sidecar (ScaleTail pattern)

Defined in [`stacks/dashboard/docker-compose.yaml`](../stacks/dashboard/docker-compose.yaml). The pattern comes from [tailscale-dev/ScaleTail](https://github.com/tailscale-dev/ScaleTail).

A **sidecar** is a second container whose only job is to give another container a feature. Here, the feature is "be on the tailnet with a name and an HTTPS certificate".

```yaml
tailscale-home:
  image: tailscale/tailscale:latest
  hostname: home                         # → home.your-tailnet.ts.net
  environment:
    - TS_HOSTNAME=home
    - TS_STATE_DIR=/var/lib/tailscale
    - TS_SERVE_CONFIG=/config/serve.json # what to publish (see below)
    - TS_USERSPACE=true                  # no /dev/net/tun or NET_ADMIN needed
    - TS_AUTH_ONCE=true                  # only log in on first start
    - TS_BOOT_TIMEOUT=24h
    - TS_ENABLE_HEALTH_CHECK=true
    - TS_LOCAL_ADDR_PORT=127.0.0.1:41234 # health endpoint for the healthcheck
  volumes:
    - ./tailscale-home/config:/config:ro
    - ./tailscale-home/state:/var/lib/tailscale
  networks: [frontend]
```

Why a separate machine instead of just using `my-nas`?

| | NAS-level `my-nas` | Sidecar `home` |
|---|---|---|
| Address | `http://100.x.y.z:3000` | `https://home.your-tailnet.ts.net` |
| HTTPS | ❌ plain HTTP plus a port number | ✅ real Let's Encrypt certificate |
| Needs a port open on the LAN | yes | **no**: it reaches apps over the Docker network |
| Separate ACL rules possible | one machine for everything | yes, `home` can be shared on its own |
| Good for | quick admin access to any app | apps you use every day, apps that *require* HTTPS (Obsidian, CouchDB sync from a phone) |

**Userspace mode** (`TS_USERSPACE=true`) means Tailscale handles networking inside its own process instead of creating a kernel network interface. It's slightly slower, but the container needs no special privileges. That's fine for a dashboard.

### First login

```bash
cd /volume1/docker/dashboard
docker compose up -d tailscale-home
docker logs -f tailscale-home      # look for: "To authenticate, visit: https://login.tailscale.com/a/…"
```

Open the link, approve the device, then disable key expiry for `home` in the admin console.

---

## 3. `serve.json`, line by line

File: [`stacks/dashboard/tailscale-home/config/serve.json`](../stacks/dashboard/tailscale-home/config/serve.json)

`tailscale serve` is a built-in reverse proxy. It terminates HTTPS using the tailnet's certificate and forwards each request to a backend.

```json
{
  "TCP": {
    "443":  { "HTTPS": true },
    "80":   { "HTTP":  true },
    "8443": { "HTTPS": true },
    "8444": { "HTTPS": true }
  },
```

- **`TCP`** lists the ports the `home` machine listens on, and whether Tailscale should treat each one as HTTPS (decrypt it with the tailnet certificate) or plain HTTP.
- Port **443** is the default for `https://home.your-tailnet.ts.net`.
- Port **80** is plain HTTP on the same name, which is handy for very old clients.
- Ports **8443** and **8444** are extra HTTPS ports, one for each additional app.

```json
  "Web": {
    "${TS_CERT_DOMAIN}:443":  { "Handlers": { "/": { "Proxy": "http://homepage:3000" } } },
    "${TS_CERT_DOMAIN}:80":   { "Handlers": { "/": { "Proxy": "http://homepage:3000" } } },
    "${TS_CERT_DOMAIN}:8443": { "Handlers": { "/": { "Proxy": "https+insecure://obsidian:3001" } } },
    "${TS_CERT_DOMAIN}:8444": { "Handlers": { "/": { "Proxy": "http://obsidian-sync:5984" } } }
  },
```

- **`${TS_CERT_DOMAIN}`** is filled in automatically with the machine's full name (`home.your-tailnet.ts.net`), so the file never contains your real tailnet name. That makes it safe to commit.
- **`Handlers` → `"/"`** sends every path on that port to one backend.
- **`http://homepage:3000`**: the dashboard, reached by its *container name*. This works because `tailscale-home` and `homepage` share the `frontend` network.
- **`https+insecure://obsidian:3001`**: the Obsidian container serves HTTPS with a self-signed certificate. `+insecure` tells Tailscale to accept it, and the connection from your browser is still properly encrypted by Tailscale's real certificate.
- **`http://obsidian-sync:5984`**: CouchDB for the Obsidian LiveSync plugin. The phone app *requires* HTTPS, which is the reason this port exists.

```json
  "AllowFunnel": {
    "${TS_CERT_DOMAIN}:443": false
  }
}
```

- **Funnel** would publish the site on the **public internet**. It's deliberately set to `false`, so only devices on your tailnet can open these addresses.

### Adding another app to the sidecar

Say you want Komga at `https://home.your-tailnet.ts.net:8445`:

1. Make sure `tailscale-home` can reach Komga. Komga lives inside gluetun's network, so the backend is `http://gluetun:25600` *if* `tailscale-home` is on `servarrnetwork`. Add that network to the sidecar first.
2. Add `"8445": { "HTTPS": true }` under `TCP`.
3. Add `"${TS_CERT_DOMAIN}:8445": { "Handlers": { "/": { "Proxy": "http://gluetun:25600" } } }` under `Web`.
4. Run `docker compose restart tailscale-home`.
5. Add the new address to Homepage's `HOMEPAGE_ALLOWED_HOSTS` if the dashboard links to it.

---

## 4. HTTPS certificates

For `https://…ts.net` addresses to work, you need to do this once in the admin console:

1. Go to **DNS → MagicDNS** and turn it **on**.
2. Go to **DNS → HTTPS Certificates** and turn it **on**.

Tailscale then gets a Let's Encrypt certificate for each machine name on first use. The first request can take about 10 seconds; after that it's instant.

> 🔍 **Privacy note:** certificates are logged in public Certificate Transparency logs, so the *machine names* (`home`, `my-nas`) and your tailnet name become publicly visible. Nobody can *connect* to them, but avoid machine names that reveal anything personal.

---

## 5. MagicDNS names vs Tailscale IPs

| Form | Example | When to use |
|---|---|---|
| Short name | `http://my-nas:8989` | From a laptop on the tailnet. Quickest to type. |
| Full name | `https://home.your-tailnet.ts.net` | Anything with HTTPS, and phones |
| Tailscale IP | `http://100.x.y.z:8989` | Links on the dashboard. Works even when DNS is misbehaving. |
| LAN IP | `http://192.168.1.50:8989` | Only at home. Breaks when you're away. |

Homepage's app links in [`stacks/dashboard/config/services.yaml`](../stacks/dashboard/config/services.yaml) use `{{HOMEPAGE_VAR_HOST}}`, which is set to the **Tailscale IP**. The same link then works at home *and* away, because Tailscale routes traffic directly over the LAN when you're home.

Find the NAS's Tailscale IP with:

```bash
docker exec tailscale tailscale ip -4
```

---

## 6. ACLs: who can reach what

By default every device on your tailnet can reach every other device. That's fine if the only devices are yours. If you ever **share the NAS with family or friends**, write an access policy under **Access controls** in the admin console.

Example: you can reach everything, and a shared "family" group can only reach Plex, Seerr and the dashboard.

```jsonc
{
  "groups": {
    "group:admins": ["you@example.com"],
    "group:family": ["family-member@example.com"]
  },
  "tagOwners": {
    "tag:nas":  ["group:admins"],
    "tag:dash": ["group:admins"]
  },
  "acls": [
    // You: everything
    { "action": "accept", "src": ["group:admins"], "dst": ["*:*"] },

    // Family: Plex + Seerr on the NAS, and the HTTPS dashboard
    { "action": "accept", "src": ["group:family"], "dst": ["tag:nas:32400,5055"] },
    { "action": "accept", "src": ["group:family"], "dst": ["tag:dash:443"] }
  ],
  "ssh": []
}
```

To apply the tags, open **Machines**, then `my-nas` **⋯ → Edit ACL tags** → `tag:nas`. Do the same for `home` with `tag:dash`.

Test it with the **Preview rules** tab before saving.

---

## 7. Why nothing is port-forwarded

| Approach | Exposed to the internet? | What can go wrong |
|---|---|---|
| Port-forward 32400, 8989 and so on on the router | **Yes**: every bot scans you within minutes | One unpatched app means a compromised NAS that holds 50 TB of data |
| Reverse proxy plus a public domain | Yes, port 443 only | Leaks your domain and home IP, and needs auth in front of every app |
| **Tailscale (this setup)** | **No** | You need the Tailscale app on every device |

To check that the router really has no forwards, look in its admin page under *Port forwarding / Virtual servers / NAT* and make sure the list is empty. Also turn **UPnP off** on the router, so no container can open a port by itself.

> Plex's *Remote Access* setting should stay **disabled** (Plex → Settings → Remote Access). You watch remotely through Tailscale instead, and Plex treats tailnet clients as local.

---

## 8. Setting up a phone or laptop

1. Install **Tailscale** from the App Store, Play Store or tailscale.com/download.
2. Sign in with the **same account** you used for the NAS.
3. Turn the VPN toggle on.
4. Open `https://home.your-tailnet.ts.net`. You should see the dashboard.
5. Optional: add the dashboard to your home screen (Safari share sheet → *Add to Home Screen*).

Phone-specific tips:

- **iOS "VPN On Demand"**: Tailscale app → Settings → VPN On Demand → *Always*. The phone then stays connected and the dashboard always loads.
- **Obsidian LiveSync** needs `https://home.your-tailnet.ts.net:8444` as the CouchDB URL (see [11-apps](11-apps.md)).
- **Plex app**: sign in normally. It finds the server through Tailscale automatically. If it doesn't, add `100.x.y.z:32400` as a custom server address.
- If you also use a commercial VPN on the phone, you can't run both at once on iOS. Tailscale has to be the active VPN.

---

## 9. Nginx Proxy Manager (parked)

[`stacks/optional/proxy/docker-compose.yaml`](../stacks/optional/proxy/docker-compose.yaml) holds **Nginx Proxy Manager** (NPM). It is **not running**. `tailscale serve` replaced it.

Bring NPM back only if you need one of these:

- A **public** website or app on your own domain, for people *without* Tailscale. You would then need port 443 forwarded, plus authentication (Authelia or Authentik) in front.
- Nice **LAN-only** names like `https://sonarr.home.example.com`, using a DNS-challenge certificate and a local DNS server.
- Advanced routing that `serve.json` can't do: header rewrites, path-based routing to many apps, or basic auth.

NPM uses `network_mode: host` and binds ports 80, 81 and 443 on the NAS. Check that nothing else is using them first (`sudo ss -tlnp | grep -E ':(80|81|443) '`).

---

## Common problems

| Symptom | Likely cause | Fix |
|---|---|---|
| `home.your-tailnet.ts.net` doesn't resolve | MagicDNS off, or your device's Tailscale is off | Turn MagicDNS on; check the app is connected |
| "Your connection is not private" on first load | The certificate is still being issued | Wait 10–30 s and reload. Check HTTPS Certificates is enabled. |
| Dashboard says *Host validation failed* | Name missing from `HOMEPAGE_ALLOWED_HOSTS` | Add it in `stacks/dashboard/.env`, then `docker compose up -d homepage` |
| `tailscale-home` keeps restarting | State lost, so it needs a new login | `docker logs tailscale-home`, follow the login link |
| NAS vanished from the tailnet after months | Key expiry | Admin console → machine → **Disable key expiry**, then re-authenticate |
| Works at home, not on 5G | Device's Tailscale is off, or a links point at the LAN IP | Use the Tailscale IP or MagicDNS names in links |
| Slow streaming away from home | Traffic is going through a DERP relay instead of direct | `tailscale ping my-nas` shows "via DERP". Try another network; UDP may be blocked. |

Useful commands:

```bash
docker exec tailscale tailscale status          # every device the NAS can see
docker exec tailscale tailscale ping <device>   # direct vs relayed path
docker exec tailscale-home tailscale serve status
docker exec tailscale-home tailscale cert --help
```

---

## Further reading

- Tailscale in Docker: https://tailscale.com/kb/1282/docker
- `tailscale serve`: https://tailscale.com/kb/1312/serve
- ScaleTail sidecar examples: https://github.com/tailscale-dev/ScaleTail
- ACL syntax: https://tailscale.com/kb/1337/acl-syntax
- HTTPS certificates: https://tailscale.com/kb/1153/enabling-https
- Next: [13 · Operations](13-operations.md)
