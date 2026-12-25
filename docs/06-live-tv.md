# 06 · Live TV in Plex

> **What this does:** this stack makes live TV channels show up inside Plex's **Live TV & DVR** tab, with a channel guide and recording, as if you had a real network TV tuner. Tvheadend collects the channel streams, Antennas pretends to be an HDHomeRun tuner so Plex will accept them, Dispatcharr manages IPTV playlists and the guide, and Sportarr finds and records sports events.
>
> Compose file: [`stacks/livetv/docker-compose.yaml`](../stacks/livetv/docker-compose.yaml).

---

## How the pieces fit

```mermaid
flowchart LR
    SRC[("Channel sources<br/>M3U playlists / tuners")] --> DI[Dispatcharr :9191<br/>playlists + EPG]
    SRC --> TVH
    DI -->|cleaned M3U + XMLTV guide| TVH[Tvheadend :9981<br/>channels · EPG · recordings]
    TVH -->|HTSP :9982| KODI[Kodi / other clients]
    TVH -->|channel list| AN[Antennas :5004<br/>fake HDHomeRun]
    AN -->|"I'm a tuner!"| PX[Plex<br/>Live TV & DVR]
    PX -->|stream URL on LAN| TVH
    SP[Sportarr :1867] -->|find events| PRW[Prowlarr]
    SP --> MED[("/volume1/Media")]
    PX --> VIEW[TV / phone]
```

**Why the fake tuner?** Plex's DVR only supports a short list of tuner types (HDHomeRun and a few others). It has no "add an M3U URL" button. Antennas speaks the HDHomeRun discovery API and hands Plex Tvheadend's channels.

---

## At a glance

| Container | Image | Port(s) | Network | Config folder |
|---|---|---|---|---|
| `dispatcharr` | `ghcr.io/dispatcharr/dispatcharr` | 9191 | `servarrnetwork` · `172.39.0.40` | named volume `dispatcharr_dispatcharr_data` |
| `tvheadend` | `lscr.io/linuxserver/tvheadend` | 9981 (web + streams), 9982 (HTSP) | `servarrnetwork` · `172.39.0.41` | `livetv/tvheadend/config/` · recordings in `livetv/tvheadend/recordings/` |
| `antennas` | `thejf/antennas` | 5004 | `servarrnetwork` · `172.39.0.42` | none (all env vars) |
| `sportarr` | `sportarr/sportarr` | 1867 | `servarrnetwork` · `172.39.0.43` | `livetv/sportarr/config/` |

Dispatcharr and Tvheadend both get `/dev/dri`, so they can use the Intel iGPU to transcode or remux streams if needed.

---

## The `.env` for this stack

```dotenv
TZ=Etc/UTC
PUID=1000
PGID=100
LAN_IP=192.168.1.50         # the NAS on your LAN
TVH_ADMIN_USER=admin        # your Tvheadend admin login
TVH_ADMIN_PASS=changeme
TVH_PLEX_USER=plex          # low-privilege user ONLY for Antennas/Plex
TVH_PLEX_PASS=changeme
ANTENNAS_UUID=              # any UUID; generate once with: uuidgen
```

### Why a separate low-privilege Tvheadend user?

Antennas has to put a username and password **inside the stream URLs** it gives Plex:

```text
http://plex:changeme@192.168.1.50:9981/stream/channel/...
```

Those URLs end up in Plex's database and logs. If they used the **admin** account, anyone who saw a log line could reconfigure Tvheadend. The `plex` user can only **stream**, so a leak is much less serious.

### Why `LAN_IP`?

There are two different addresses in Antennas' config:

```yaml
- TVHEADEND_URL=http://${TVH_PLEX_USER}:${TVH_PLEX_PASS}@tvheadend:9981          # Antennas → TVH (Docker network)
- TVHEADEND_STREAM_URL=http://${TVH_PLEX_USER}:${TVH_PLEX_PASS}@${LAN_IP}:9981   # Plex → TVH (LAN)
- ANTENNAS_URL=http://${LAN_IP}:5004                                             # Plex → Antennas (LAN)
```

Antennas can reach Tvheadend by its container name. **Plex uses host networking**, though, so it can't resolve Docker names like `tvheadend`, and it needs addresses on the LAN. That's what `LAN_IP` is for.

---

## Step-by-step setup

### 1. Start the stack

```bash
cd /volume1/docker/livetv
cp .env.example .env && nano .env
uuidgen                     # paste into ANTENNAS_UUID
docker compose up -d
```

> The Dispatcharr volume is declared `external: true` with a fixed name, so it must already exist. On a fresh install, create it first:
> ```bash
> docker volume create dispatcharr_dispatcharr_data
> ```

### 2. Dispatcharr: playlists and guide (port 9191)

[Dispatcharr](https://github.com/Dispatcharr/Dispatcharr) is an IPTV manager. It merges M3U playlists, maps channels to guide (EPG) data, and outputs one clean playlist plus a guide.

1. Open `http://192.168.1.50:9191` and create the admin account.
2. **M3U Accounts → Add:** paste your provider's M3U URL (or upload a file). Set **Max streams** to your provider's limit.
3. **EPG → Add:** the XMLTV guide URL from the same provider (or a public one).
4. **Channels:** pick the channels you actually want, put them in groups, number them, and **match each to an EPG entry** (auto-match, then fix the misses).
5. Note the **output URLs** (Dispatcharr shows them for the M3U and EPG). Tvheadend will use these.

### 3. Tvheadend: channels, guide, recordings (port 9981)

1. Open `http://192.168.1.50:9981`. The first-run **wizard** appears:
   - **Language:** your language · **Network:** pick **IPTV Automatic Network**
   - **M3U URL:** Dispatcharr's output playlist URL
   - **Map all services:** ✅ yes
2. **Configuration → Users → Access Entries → Add**
   - Username: `admin` → ✅ all permissions (this is you).
   - Username: `plex` → ✅ **Streaming** (basic), ✅ **Video recorder** (basic), **everything else off**. Allowed networks: `192.168.1.0/24` plus `172.39.0.0/24`.
3. **Configuration → Users → Passwords → Add:** set passwords for both users (matching `.env`).
4. **Configuration → Channel/EPG → EPG Grabber Modules:** enable **External: XMLTV** and point it at Dispatcharr's EPG URL. Then go to **EPG Grabber → Re-run internal EPG grabbers**.
5. **Configuration → Recording → Digital Video Recorder Profiles → (Default):** **Recording system path** `/recordings`.

### 4. Antennas (port 5004)

Nothing to click: it's all environment variables. Check it's answering like an HDHomeRun:

```bash
curl -s http://192.168.1.50:5004/discover.json
# {"FriendlyName":"Antennas","ModelNumber":"HDTC-2US","TunerCount":2,...}
curl -s http://192.168.1.50:5004/lineup.json | head -c 300
```

`TUNER_COUNT=2` means Plex will record or watch **two channels at once**. Raise it only if your IPTV provider allows more simultaneous streams.

### 5. Add the tuner in Plex

1. **Plex → Settings → Live TV & DVR → Set Up Plex DVR**
2. If Antennas isn't found automatically: **Don't see your HDHomeRun device? Enter its network address manually** → `192.168.1.50:5004`.
3. Plex lists the channels. Leave them all ticked.
4. **Guide:** choose **"Have an XMLTV guide on your server? Click here to use that instead"** → paste Dispatcharr's EPG URL. Plex's own guide only knows over-the-air channels in some countries.
5. Finish. The **Live TV** tab appears in every Plex app.

### 6. Sportarr (port 1867)

[Sportarr](https://github.com/Sportarr/Sportarr) works like Sonarr for sports: it tracks leagues and events, searches your indexers, and files downloads into your library.

1. Open `http://192.168.1.50:1867`.
2. **Settings → Indexers:** connect **Prowlarr** (`http://prowlarr:9696` on `servarrnetwork`) or add it as an app in Prowlarr.
3. **Settings → Download Clients → qBittorrent:** host `gluetun`, port `8080`. Sportarr is on `servarrnetwork`, not inside gluetun, so it can't use `localhost`.
4. **Root folder:** `/Media/Sports` (it sees the whole `/Media`, so hardlinks work the same as for Sonarr; see [04 · Media stack](04-media-stack.md)).
5. Add leagues or teams you follow and set a quality profile.
6. Add `HOMEPAGE_VAR_SPORTARR_KEY` to the dashboard `.env` if you want it on Homepage.

---

## How to check it works

```bash
docker ps --format '{{.Names}}\t{{.Status}}' | grep -E 'dispatcharr|tvheadend|antennas|sportarr'

# Tvheadend answers with the low-privilege user (should return JSON, not 401):
curl -s -u plex:changeme "http://192.168.1.50:9981/api/channel/grid?limit=3" | head -c 200

# Antennas sees channels:
curl -s http://192.168.1.50:5004/lineup.json | grep -o '"GuideName"' | wc -l
```

- **Tvheadend → Status → Subscriptions** shows Plex while you watch a channel.
- **Plex → Live TV:** the guide has programme names (not just "Channel 101"), and a test recording lands in **Recordings**.

---

## Common problems

| Symptom | Likely cause | Fix |
|---|---|---|
| Plex can't find a tuner | Discovery doesn't cross networks | Enter `192.168.1.50:5004` manually |
| Plex finds the tuner but every channel fails | Stream URL uses a Docker name, or the wrong user/password | `TVHEADEND_STREAM_URL` must use `LAN_IP`; check the `plex` user has **Streaming** |
| `401 Unauthorized` in Antennas logs | Password mismatch or no access entry | Match `.env` to Tvheadend users; add the access entry |
| Guide is empty in Plex | Plex is using its own guide | Re-run DVR setup and choose **XMLTV** |
| Only 2 things at once, then "tuner busy" | `TUNER_COUNT=2` | Raise it (and check your provider's stream limit) |
| Stuttering streams | Provider or network | Lower bitrate in Dispatcharr; try **stream profile: remux** in Tvheadend |
| `docker compose up` errors: volume not found | External Dispatcharr volume missing | `docker volume create dispatcharr_dispatcharr_data` |
| Recordings fill the disk | Recordings folder is on `/volume1` | Set retention in the DVR profile |

---

## Further reading

- Tvheadend docs: <https://docs.tvheadend.org/>
- linuxserver Tvheadend image: <https://docs.linuxserver.io/images/docker-tvheadend/>
- Antennas: <https://github.com/jfarseneau/antennas>
- Dispatcharr: <https://github.com/Dispatcharr/Dispatcharr>
- Plex Live TV & DVR: <https://support.plex.tv/articles/225877347-live-tv-dvr/>
- Previous: [05 · Plex and requests](05-plex-and-requests.md) · Next: [07 · Comics and manga](07-comics-and-manga.md)
