# 08 · Music

**What this does:** **slskd** is a web-based Soulseek client (Soulseek is a peer-to-peer network for music). **SoulSync** sits on top of slskd. It watches playlists and artists you care about, then searches, downloads, tags and moves finished albums into `/volume1/Media/Music`, where Plex picks them up. **Picard** is parked in `stacks/optional/picard`. Start it when you want to fix tags by hand.

slskd and SoulSync live in the `servarr` stack, inside gluetun's VPN network: [`stacks/servarr/docker-compose.yaml`](../stacks/servarr/docker-compose.yaml).

```mermaid
flowchart LR
    SPOT["Spotify / Tidal<br/>(your playlists)"] -->|"OAuth login<br/>callback :8888 / :8889"| SS
    subgraph VPN["gluetun network (VPN)"]
        SS["SoulSync<br/>:8008"]
        SL["slskd<br/>:5030 · p2p :50300"]
    end
    SS -->|"search + download<br/>(slskd API key)"| SL
    SL <-->|"peers, via VPN"| P2P(("Soulseek network"))
    SL --> DL["./soulsync/downloads"]
    DL --> SS
    SS -->|"tag + move"| MUSIC[("/volume1/Media/Music")]
    MUSIC --> PLEX["Plex music library"]
    PIC["Picard (optional)<br/>:5800"] -.->|"manual tagging"| MUSIC
```

## At a glance

| Container | Image | Web UI | Network | Config folder |
|---|---|---|---|---|
| `slskd` | `slskd/slskd` | `http://192.168.1.50:5030` | gluetun | `/volume1/docker/servarr/slskd` |
| `soulsync-webui` | `boulderbadgedad/soulsync:latest` | `http://192.168.1.50:8008` | gluetun | `/volume1/docker/servarr/soulsync/config` |
| `picard` *(parked)* | `mikenye/picard:latest` | `http://192.168.1.50:5800` | default bridge | `/volume1/docker/picard/picard` |

Ports published on gluetun for this page:

| Port | What | Why it's on gluetun |
|---|---|---|
| 5030 / 5031 | slskd web UI (http / https) | slskd has no network of its own |
| 50300 | Soulseek **listen port** | Peers connect in to you through the VPN |
| 8008 | SoulSync web UI | same |
| 8888 | SoulSync Spotify OAuth callback | Spotify's login redirects your browser here |
| 8889 | SoulSync Tidal OAuth callback | same, for Tidal |

## Folder layout

```
/volume1/Media/Music/
└── Artist/
    └── Album (Year)/
        ├── 01 - Track.flac
        ├── 02 - Track.flac
        └── cover.jpg
/volume1/docker/servarr/soulsync/
├── config/config.json      ← SoulSync settings (incl. slskd API key)
├── downloads/              ← shared with slskd as /app/downloads
├── Staging/                ← albums being checked/tagged
└── logs/
```

`Artist/Album/Track` is the layout Plex, Picard and almost every music app expect. Avoid "Various/Downloads/…" dumps.

---

## slskd

### Why it runs behind the VPN

Soulseek is peer-to-peer, so other users see the IP you connect from. Running slskd inside gluetun means they see the VPN's IP. Port **50300** is published on gluetun so incoming peer connections can reach you. That makes searches and downloads far more reliable.

> **Port forwarding note:** with ProtonVPN, only the *forwarded* port is truly reachable from outside, and it changes on reconnect. qBittorrent has `qbt-port-sync` to follow it. slskd doesn't, so set slskd's listen port to match if you need full inbound connectivity. Downloads still work without it.

### Setup

1. Start it: `cd /volume1/docker/servarr && docker compose up -d slskd`
2. Open `http://192.168.1.50:5030`. The default login is `slskd` / `slskd`. **Change it now:** **System → Options → Edit**:

```yaml
web:
  authentication:
    username: <your-user>
    password: <a-long-password>
    api_keys:
      soulsync:
        key: <paste output of: openssl rand -hex 32>
        role: readwrite
soulseek:
  username: <your-soulseek-name>
  password: <your-soulseek-password>
  listen_port: 50300
directories:
  downloads: /app/downloads
  incomplete: /app/downloads/incomplete
shares:
  directories:
    - /volume1/Media/Music
```

   `SLSKD_REMOTE_CONFIGURATION=true` in compose is what lets you edit this file from the web UI. The file itself is `./slskd/slskd.yml`.
3. **Save → restart** the container: `docker restart slskd`.
4. **Sharing:** Soulseek etiquette is to share back. The `shares` block above shares your music read-only to peers. Some users block people who share nothing.

### Generating an API key

```bash
openssl rand -hex 32
```

Put it under `web.authentication.api_keys` as shown. SoulSync needs it in the next section.

---

## SoulSync

SoulSync replaced Lidarr here. Instead of tracking whole discographies, it starts from what you actually listen to (Spotify/Tidal playlists, followed artists), finds each album on Soulseek through slskd, then checks, tags and files it.

### Why the OAuth callbacks are on 8888 / 8889

When you click "Connect Spotify", Spotify asks you to log in and then **redirects your browser** to a callback URL with a one-time code. That URL must reach SoulSync:

```
http://192.168.1.50:8888/callback     ← Spotify
http://192.168.1.50:8889/callback     ← Tidal
```

SoulSync lives in gluetun's network, so those ports are published on gluetun. `SOULSYNC_SPOTIFY_CALLBACK_PORT=8888` and `SOULSYNC_TIDAL_CALLBACK_PORT=8889` tell SoulSync which ports to listen on.

> Spotify only accepts callback URLs you register in your app at <https://developer.spotify.com/dashboard>. Add **exactly** the URL SoulSync shows you, including `http://`, the IP and the port. Do the login from a device on your LAN (or on Tailscale with the Tailscale IP registered).

### Setup

1. Make sure slskd is running and you have its API key.
2. `docker compose up -d soulsync`, then open `http://192.168.1.50:8008`.
3. **Settings → Downloads → Soulseek:**
   - URL: `http://localhost:5030`. They share gluetun's localhost, so no IP is needed.
   - API key: the key you put in `slskd.yml`.
4. **Settings → Library:** transfer folder `/app/Transfer`, which is `/volume1/Media/Music` on the host.
5. **Settings → Services:** connect Spotify and/or Tidal (see the callback note above).
6. Add a playlist or artist to watch, run a sync, and watch it move through *Searching → Downloading → Staging → Transferred*.

---

## Picard (optional, for manual tagging)

[MusicBrainz Picard](https://picard.musicbrainz.org/) fingerprints your files, matches them to the MusicBrainz database and writes correct tags and cover art. It's parked because you only need it occasionally.

```bash
# Copy the parked stack to the NAS once, then:
cd /volume1/docker/picard
docker compose up -d          # open http://192.168.1.50:5800 (a desktop in your browser)
# …tag things…
docker compose down           # stop it again when done
```

Workflow inside Picard: **Add Folder** → `/volume1/Media/Music/<Artist>` → **Scan** (AcoustID fingerprint) → check matches → **Save**. Then in Plex: Music library → ⋯ → **Refresh All Metadata**.

> Port **5900** (VNC) is also published. If you don't use a VNC client, remove that line. Fewer open ports is better.

## How to check it works

```bash
docker ps --filter name=slskd --filter name=soulsync
# slskd connected to Soulseek?
docker logs slskd 2>&1 | grep -iE "logged in|connected" | tail -3
# SoulSync can reach slskd?
docker exec gluetun wget -qO- --header "X-API-Key: <your-slskd-key>" http://127.0.0.1:5030/api/v0/application | head -c 300
```

The slskd web UI's top bar should show **Connected**, and a test search should return results within ~10 seconds.

## Common problems

| Symptom | Cause | Fix |
|---|---|---|
| slskd says *Disconnected* | Soulseek login wrong, or gluetun reconnecting | Check credentials in `slskd.yml`; `docker logs gluetun` |
| Searches return little, downloads stall | Peers can't connect in | Make the listen port match the VPN's forwarded port |
| SoulSync: *401 Unauthorized* from slskd | API key mismatch | Re-copy the key from `slskd.yml` into SoulSync settings |
| Spotify login fails with *INVALID_CLIENT: Invalid redirect URI* | Callback URL not registered exactly | Add the exact URL in the Spotify developer dashboard |
| Albums stuck in Staging | Tag/quality check failed | Read `./soulsync/logs`; adjust quality rules |
| Plex shows "Unknown Artist" | Bad or missing tags | Run Picard on that folder, then refresh Plex |
| `Permission denied` in Music | PUID/PGID mismatch | `ls -ln /volume1/Media/Music`; match `.env` |

SoulSync and Picard use `:latest`, and slskd has no tag at all, which means latest. Pin versions if stability matters more than new features.

## Further reading

- slskd: <https://github.com/slskd/slskd> · config reference: <https://github.com/slskd/slskd/blob/master/docs/config.md>
- SoulSync: <https://github.com/Nezreka/SoulSync>
- MusicBrainz Picard: <https://picard-docs.musicbrainz.org/>
- Plex music naming: <https://support.plex.tv/articles/200265296-adding-music-media-from-folders/>
