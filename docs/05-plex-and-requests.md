# 05 · Plex, requests and library upkeep

> **What this does:** Plex streams your library to every TV, phone and browser. Seerr gives you (and family) a Netflix-style page to *request* things, and it passes requests to Sonarr and Radarr. Agregarr builds Plex collections, Maintainerr cleans up stuff nobody watches, and Tdarr uses the CPU's built-in GPU to shrink or fix files.
>
> Compose files: [`stacks/plex/docker-compose.yaml`](../stacks/plex/docker-compose.yaml) (Plex, Seerr, Agregarr; called `plex-docker/` on the NAS) and [`stacks/servarr/docker-compose.yaml`](../stacks/servarr/docker-compose.yaml) (Tdarr, Maintainerr).

---

## How the pieces fit

```mermaid
flowchart LR
    FAM[Family / you] -->|request| SE[Seerr :5055]
    SE -->|TV| SO[Sonarr]
    SE -->|Movies| RA[Radarr]
    SO & RA -->|download + hardlink| LIB[("/volume1/Media")]
    LIB --> PX[Plex :32400]
    PX -->|stream| TV[TVs, phones, browsers]
    SE <-->|users + watch status| PX
    AG[Agregarr :7171] -->|collections| PX
    MA[Maintainerr :6246] -->|rules: watched + old| PX
    MA -->|unmonitor / delete| SO & RA
    TD[Tdarr :8265] -->|transcode with iGPU| LIB
```

---

## At a glance

| Container | Image | Port | Network | Config folder |
|---|---|---|---|---|
| `plex` | `lscr.io/linuxserver/plex` | 32400 | **host** | `plex-docker/plex/` |
| `seerr` | `ghcr.io/seerr-team/seerr` | 5055 | default bridge | `plex-docker/overseer/config/` |
| `agregarr` | `bitr8/agregarr` | 7171 | default bridge | `plex-docker/agregarr/` |
| `maintainerr` | `ghcr.io/maintainerr/maintainerr` | 6246 | `servarrnetwork` · `172.39.0.5` | `servarr/maintainerr/` |
| `tdarr` | `ghcr.io/haveagitgat/tdarr` | 8265 (UI), 8266 (server) | `servarrnetwork` · `172.39.0.4` | `servarr/tdarr/` |

---

## Plex

### Why host networking?

```yaml
network_mode: host
```

Plex uses discovery protocols (GDM, DLNA, SSDP) so TVs and apps on your LAN can **find** it automatically, and those don't work through Docker's NAT. With host networking, Plex binds straight to `192.168.1.50:32400` like a normal program.

> The `ports: - 32400:32400` line in the compose file is **ignored** in host mode. It's harmless, but it doesn't do anything.

### Hardware transcoding (QuickSync)

```yaml
devices:
  - /dev/dri:/dev/dri   # Intel iGPU
```

The NAS's Intel CPU has **QuickSync**, a built-in video encoder. Passing `/dev/dri` lets Plex transcode several 1080p/4K streams at a time with almost no CPU load.

Requirements:

1. A **Plex Pass** subscription (hardware transcoding is a Plex Pass feature).
2. **Plex → Settings → Transcoder → ✅ Use hardware acceleration when available**, plus ✅ *Use hardware-accelerated video encoding*.
3. Check the device exists on the NAS:
   ```bash
   ls -l /dev/dri        # should list card0 and renderD128
   ```

While something is transcoding, **Plex dashboard → Now Playing** shows `(hw)` next to the stream.

### First-time setup and the claim token

A brand-new Plex server needs to be "claimed" (linked to your Plex account):

1. Go to <https://plex.tv/claim> and copy the token (`claim-xxxx…`). **It expires in 4 minutes.**
2. Put it in `stacks/plex/.env`:
   ```dotenv
   PLEX_CLAIM=claim-<token-from-plex.tv>
   ```
3. Start Plex quickly:
   ```bash
   cd /volume1/docker/plex-docker && docker compose up -d plex
   ```
4. Open `http://192.168.1.50:32400/web` and finish the wizard.
5. **Delete the token from `.env` afterwards.** It's single-use and isn't needed again.

> ⚠️ Keep the claim token in `.env`, never pasted into the compose file. Compose files get copied, shared and
> committed; `.env` doesn't.

### Libraries

Container paths mirror the host. For example, `/volume1/Media/TV Shows` is mounted as `/volume1/Media/TVShows` (no space).

**Settings → Manage → Libraries → Add Library**

| Library type | Name | Folder (inside the container) | Agent / notes |
|---|---|---|---|
| Movies | Movies | `/volume1/Media/Movies` | Plex Movie |
| TV Shows | TV Shows | `/volume1/Media/TVShows` | Plex Series |
| TV Shows | Anime | `/volume1/Media/Anime` | Plex Series, **Episode ordering: Absolute** if you use absolute numbering |
| Movies | Anime Movies | `/volume1/Media/AnimeMovies` | |
| TV Shows | Animation | `/volume1/Media/Animation` | |
| Movies | Animated Movies | `/volume1/Media/AnimatedMovies` | |
| Movies | `<Language>` Movies | `/volume1/Media/<Language>Movies` | Set the library **language** so metadata matches |
| Music | Music | `/volume1/Media/Music` | Plex Music |

Recommended settings:

- **Settings → Library → ✅ Scan my library automatically** (Sonarr/Radarr also notify Plex).
- **Settings → Library → ✅ Run a partial scan when changes are detected**
- **Settings → Network → Custom server access URLs:** add `http://100.x.y.z:32400` so Plex apps can connect over Tailscale.
- **Settings → Remote Access:** leave it **off** if you only use Tailscale (no router port forward needed).

### Getting your Plex token (for Homepage and dash-stats)

1. Open any item in Plex Web → **⋯ → Get Info → View XML**.
2. The URL contains `X-Plex-Token=…`. That value is your token.
3. Put it in `stacks/dashboard/.env` as `HOMEPAGE_VAR_PLEX_TOKEN=`. **Never commit it.**

---

## Seerr: requests

[Seerr](https://github.com/seerr-team/seerr) is the request page. Users sign in with their Plex account, search, and click **Request**.

1. Open `http://192.168.1.50:5055` → **Sign in with Plex**.
2. **Plex server:** host `192.168.1.50`, port `32400` → **Sync Libraries** → tick the libraries Seerr should check for "already available".
3. **Services → Add Radarr Server**
   - **Hostname:** `192.168.1.50`, **Port:** `7878`. Radarr's port is published on gluetun, and Seerr isn't on `servarrnetwork`, so use the LAN IP.
   - **API Key:** Radarr → Settings → General
   - **Quality Profile:** HD-1080p · **Root Folder:** `/Media/Movies`
   - ✅ **Default Server**
4. **Services → Add Sonarr Server:** same idea with port `8989`, root folder `/Media/TV Shows`. Set a separate **Anime** root folder and profile under *Anime* settings.
5. **Users → Import Plex Users** → set per-user request limits if you like.
6. **Settings → Notifications:** optional (Discord, email, ntfy and so on).

---

## Agregarr: automatic collections

[Agregarr](https://github.com/bitr8/agregarr) creates and refreshes Plex **collections**, for example "Trending this week", IMDb Top 250 or "Recently added anime", and can pin them to the Home screen.

1. Open `http://192.168.1.50:7171` and connect Plex (`192.168.1.50:32400` + your token).
2. Add a source (Trakt, IMDb list, TMDB, Letterboxd and so on) → choose the target library.
3. Pick how often to refresh and whether to show the collection on Home or Recommended.
4. If you want missing items requested automatically, connect Sonarr and Radarr too, but start with **don't request**.

---

## Maintainerr: cleanup rules

Your volume is nearly full, and Maintainerr is the main tool for staying under control. It runs **rules** against Plex and the *arrs and puts matching items into a collection. They're deleted after a grace period, so users get a "Leaving soon" warning.

1. Open `http://192.168.1.50:6246` → **Settings**:
   - **Plex:** `192.168.1.50:32400`, sign in.
   - **Radarr:** `http://gluetun:7878` + API key (Maintainerr is on `servarrnetwork`, so it uses gluetun's name).
   - **Sonarr:** `http://gluetun:8989` + API key.
   - **Seerr (optional):** `http://192.168.1.50:5055`, which lets Maintainerr clear old requests.
2. **Rules → Add rule** — an example that's safe to start with:

```text
Name:     Movies watched & untouched for 6 months
Library:  Movies
Rules:    Plex  › Last viewed at    › before   › 180 days ago
     AND  Plex  › Times viewed      › bigger   › 0
     AND  Radarr› Date added        › before   › 365 days ago
Action:   Delete (Radarr: unmonitor + delete files)
Collection: "Leaving Soon" (show on Plex Home ✅)
Delete after: 30 days
```

3. Leave **Run rules automatically** off at first. Click **Test** and check the list of matches before letting it delete anything.

---

## Tdarr: transcoding with the iGPU

[Tdarr](https://home.tdarr.io/) scans the library and runs **flows** on each file, for example "if the video is H.264 1080p, re-encode to HEVC with QuickSync", "remove unwanted audio tracks" or "check the file isn't corrupt".

| Setting in compose | Meaning |
|---|---|
| `internalNode=true` | Runs a worker **node** inside the server container |
| `nodeName=nasnode` | Name shown in the UI |
| `/dev/dri` | Gives the node the Intel iGPU |
| `/volume1/Media:/Media` | Library access |
| `/volume1/Media/Transcode` | Scratch folder (the "transcode cache") |

Setup:

1. Open `http://192.168.1.50:8265`.
2. **Libraries → + Library**
   - **Source:** `/Media/TV Shows` (one library per folder)
   - **Transcode cache:** `/volume1/Media/Transcode`
   - **Filters:** skip files already in HEVC.
3. **Flows:** start from the built-in *"Transcode to HEVC with QSV"* style template. Order matters: check the codec → encode → replace the original only if it's smaller.
4. **Nodes → nasnode:** set **Transcode GPU workers = 1–2**, **CPU workers = 0–1**. The CPU is modest, so keep CPU workers low.
5. Do a **test run on a single file** before turning it on for a whole library.

> 💡 Tdarr can free a *lot* of space on a large H.264 library. It's also slow and changes your files, so back up first (see [13 · Operations](13-operations.md)) and do one library at a time.

---

## How to check it works

```bash
docker ps --format '{{.Names}}\t{{.Status}}' | grep -E 'plex|seerr|agregarr|maintainerr|tdarr'
curl -s -o /dev/null -w '%{http_code}\n' http://192.168.1.50:32400/identity    # 200
docker exec plex ls -l /dev/dri                                                 # iGPU visible
```

- **Plex → Settings → Troubleshooting:** no warnings; play something and force a lower quality to see `(hw)` transcoding.
- **Seerr:** request a test movie → it shows up in Radarr's queue within a minute.
- **Maintainerr → Rules → Test:** the matches look sensible.

---

## Common problems

| Symptom | Likely cause | Fix |
|---|---|---|
| Plex wizard says "no server found" | Claim token expired (4 min) | Get a new one, restart Plex quickly |
| Transcodes don't show `(hw)` | No Plex Pass, the setting is off, or `/dev/dri` isn't passed | Check all three; `docker exec plex ls /dev/dri` |
| TV apps can't find the server | Plex isn't on host networking | Keep `network_mode: host` |
| Seerr can't reach Radarr/Sonarr | Used `radarr` as the hostname | Use `192.168.1.50` + port (published on gluetun) |
| Requested items never appear in Plex | Sonarr/Radarr → Plex connection missing | **Settings → Connect → Plex Media Server** in each |
| Maintainerr matched far too much | Rule too broad (an OR where you meant AND) | Use **Test**; keep auto-run off until happy |
| Tdarr files fail with "QSV init error" | iGPU busy, or a plugin is set to NVENC | Pick QSV/VAAPI plugins; lower GPU workers |
| Plex "unclaimed" after a reinstall | Old Preferences.xml from a different server | Re-claim with a fresh token |

---

## Further reading

- linuxserver Plex image: <https://docs.linuxserver.io/images/docker-plex/>
- Plex hardware transcoding: <https://support.plex.tv/articles/115002178853-using-hardware-accelerated-streaming/>
- Finding your Plex token: <https://support.plex.tv/articles/204059436-finding-an-authentication-token-x-plex-token/>
- Seerr docs: <https://docs.seerr.dev/>
- Maintainerr docs: <https://docs.maintainerr.info/>
- Tdarr docs: <https://docs.tdarr.io/>
- TRaSH Guides (Plex settings): <https://trash-guides.info/Plex/>
- Previous: [04 · Media stack](04-media-stack.md) · Next: [06 · Live TV](06-live-tv.md)
