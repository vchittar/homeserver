# 13 · Operations: running the server day to day

This guide covers what you do *after* everything is set up: updating, checking on things, freeing space, backing up and restoring, and keeping this repo in step with the NAS.

> **Rule of thumb:** change one stack at a time, read its logs after every change, and never change things on the day you have no time to fix them.

---

## Folder conventions

Every stack lives in its own folder on the NAS, and that folder holds everything the stack needs:

```
/volume1/docker/
├── servarr/                 ← one stack = one folder
│   ├── docker-compose.yaml  ← what to run         (in this repo, sanitised)
│   ├── .env                 ← secrets & settings  (NEVER in this repo)
│   ├── qbt-port-sync.sh     ← helper scripts      (in this repo)
│   ├── sonarr/              ← each app's config/database (back up, never commit)
│   ├── radarr/
│   └── …
├── dashboard/
├── livetv/
├── plex-docker/             ← "stacks/plex" in this repo
├── retro-gaming/
├── obsidian/
├── guitar/
└── tailscale/
/volume1/Media/              ← the actual movies, shows, comics, music (not backed up by default, see below)
```

| Thing | Where | In this repo? | Back it up? |
|---|---|---|---|
| `docker-compose.yaml` | `/volume1/docker/<stack>/` | ✅ sanitised copy in `stacks/<stack>/` | ✅ |
| `.env` | `/volume1/docker/<stack>/` | ❌ only `.env.example` | ✅ (encrypted!) |
| App config (`./sonarr`, `./plex`, …) | `/volume1/docker/<stack>/<app>/` | ❌ | ✅ |
| Named volumes (`romm_db`, `dispatcharr_data`, …) | Docker's own storage | ❌ | ✅ (export them, see below) |
| Tailscale `state/` | `tailscale/state`, `dashboard/tailscale-home/state` | ❌ | ✅ |
| Media | `/volume1/Media/` | ❌ | Ideally, at least the irreplaceable parts |

---

## Everyday commands

Run these from inside a stack's folder (`cd /volume1/docker/<stack>`):

```bash
docker compose ps                    # what's running, health, ports
docker compose logs -f --tail=100    # follow all logs in this stack
docker compose logs -f sonarr        # one service
docker compose up -d                 # create/start everything (safe to re-run)
docker compose up -d sonarr          # (re)create just one service
docker compose restart sonarr        # restart without recreating
docker compose stop                  # stop, keep containers
docker compose down                  # stop + remove containers (data in bind mounts survives)
```

These work from anywhere:

```bash
docker ps --format 'table {{.Names}}\t{{.Status}}'      # everything, at a glance
docker ps --filter health=unhealthy                     # only problems
docker compose ls -a                                    # every stack and its compose file
docker stats --no-stream                                # CPU/RAM per container
```

> `docker compose down -v` **deletes named volumes**, and with them databases like RomM's. Never add `-v` unless that's what you mean.

---

## Updating a stack

Most images use the `:latest` tag. That's convenient, but it means an update can bring breaking changes at any time.

```mermaid
flowchart LR
  A[Read release notes<br/>for anything major] --> B[Back up the stack's<br/>config folder]
  B --> C[docker compose pull]
  C --> D[docker compose up -d]
  D --> E[docker compose ps<br/>+ logs]
  E -->|healthy| F[Done ✅]
  E -->|broken| G[Roll back:<br/>restore config,<br/>pin old tag]
```

### The normal update

```bash
cd /volume1/docker/servarr
tar czf ~/backup-servarr-config-$(date +%F).tgz --exclude='*/logs/*' --exclude='*/MediaCover/*' sonarr radarr prowlarr bazarr
docker compose pull            # download new images (skips pinned ones)
docker compose up -d           # recreate only containers whose image changed
docker compose ps              # everything Up / healthy?
docker image prune -f          # remove the old, now-unused images
```

### Rolling back

If a new version breaks something:

1. Look up the previous version on the image's page (Docker Hub or GHCR → Tags).
2. Pin it in the compose file, for example `image: lscr.io/linuxserver/sonarr:4.0.15`.
3. Restore the config folder if the new version migrated the database:
   ```bash
   docker compose stop sonarr
   rm -rf sonarr && tar xzf ~/backup-servarr-config-YYYY-MM-DD.tgz sonarr
   docker compose up -d sonarr
   ```

### Updating the *pinned* images

Two images are held back on purpose, because updating them is riskier than usual.

**gluetun** (`pull_policy: never`: Compose won't pull it, but this is not a version pin. Pinning a tag such as
`qmcgaw/gluetun:v3.40.0` is better, and then updating means editing that tag.)

Twelve containers share gluetun's network. When gluetun is recreated, *all of them* are recreated too, and they lose network access until the tunnel is back.

```bash
cd /volume1/docker/servarr
docker pull qmcgaw/gluetun:latest               # fetch new image manually
docker compose up -d --dry-run 2>&1 | head -40  # see exactly what will be recreated
# pick a quiet moment (nothing downloading or streaming), then:
docker compose up -d
docker logs -f gluetun        # wait for "Public IP address is …" and a forwarded port
docker compose ps             # dependents come back healthy
```

If the new gluetun won't connect, retag the old image: `docker images qmcgaw/gluetun` lists both IDs, and `docker tag <old-id> qmcgaw/gluetun:latest` followed by `up -d` restores it.

**CLU** (pinned by `@sha256:` digest)

A digest identifies *one exact build*, so it never changes underneath you.

```bash
docker pull allaboutduncan/comic-utils-web:latest
docker inspect --format '{{index .RepoDigests 0}}' allaboutduncan/comic-utils-web:latest
# → allaboutduncan/comic-utils-web@sha256:NEWDIGEST
# 1. test it (read CLU's release notes; check your comics workflow still works)
# 2. paste the new digest into stacks/servarr/docker-compose.yaml AND the NAS copy
docker compose up -d clucomics
```

### Getting told about updates (optional)

[Diun](https://crazymax.dev/diun/) watches your images and sends a notification when a new version appears. It never updates anything itself. That's a safer habit than auto-updaters like Watchtower.

---

## Disk space

The array is RAID 5 and **almost full**. On ext4, performance drops sharply above about 95% full, and at 100% databases corrupt and downloads fail half-written.

```bash
df -h /volume1                              # overall
du -sh /volume1/Media/* | sort -rh | head   # biggest libraries (slow on 50 TB: run it in tmux)
docker system df                            # images / containers / volumes / build cache
du -sh /volume1/docker/* | sort -rh | head  # biggest app folders (Plex metadata is often huge)
```

### Safe clean-ups

| Command | What it removes | Safe? |
|---|---|---|
| `docker image prune -f` | Old *untagged* images left behind after updates | ✅ yes |
| `docker builder prune -f` | Build cache (from locally built images) | ✅ yes |
| `docker image prune -a` | **Every** image not used by a running container, including stopped stacks' images | ⚠ only if you don't need to restart stopped stacks offline |
| `docker container prune` | Stopped containers | ⚠ check `docker ps -a` first |
| `docker volume prune` | Volumes not attached to a container | ❌ **dangerous**: a stopped stack's database counts as "unattached" |
| `docker system prune -a --volumes` | All of the above | ❌ never on this server |

Other places to look for space:

- **qBittorrent / qbit_manage**: finished torrents you no longer seed (`/volume1/Media/Torrents`).
- **Maintainerr rules**: remove watched, old, or never-watched media automatically. Make sure there's a grace period.
- **Tdarr**: re-encoding big H.264 remuxes to HEVC often saves 40–60% on those files.
- **Plex**: *Settings → Troubleshooting → Clean Bundles / Optimize Database*.
- **UGOS recycle bin**: `/volume1/Media/#recycle`, emptied from the UGOS File Manager.

---

## Backups

**RAID is not a backup.** RAID 5 survives *one* failed disk. It does nothing about:

- a second disk failing during the rebuild, which is a real risk with 20 TB drives
- a command run in the wrong place (`rm -rf`), ransomware, or an app bug that wipes its own database
- fire, theft, or a power surge that takes out the whole box

If you have no backup yet, start here. The plan below protects the irreplaceable, small things first.

### What to back up, by priority

| Priority | What | Size | Why |
|---|---|---|---|
| 🔴 1 | Every `/volume1/docker/<stack>/.env` | KB | Every password and API key |
| 🔴 1 | App configs: `/volume1/docker/*/` (excluding caches) | ~10–50 GB | Months of setup: Sonarr/Radarr libraries, Plex watch history, Komga reading lists |
| 🔴 1 | Named volumes: `romm_db`, `romm_resources`, `dispatcharr_dispatcharr_data`, `mytabs_data`, `soulsync_database` | small | They live outside `/volume1/docker`, so a folder copy misses them |
| 🔴 1 | Tailscale `state/` folders | KB | Otherwise every device needs re-approving |
| 🟠 2 | Notes (`obsidian/vaults`), CouchDB data, personal app databases | small | Irreplaceable |
| 🟡 3 | Comics, music, games | GB–TB | Hard to replace |
| ⚪ 4 | Movies / TV / anime | tens of TB | Re-downloadable. Sonarr/Radarr know what you had, as long as their config is backed up (priority 1). |

### Follow 3-2-1 for priorities 1 and 2

- **3** copies of the data
- **2** different kinds of storage (the NAS array plus a USB disk, or plus the internal SSD)
- **1** copy off-site (cloud, or a disk kept at a friend's or family member's place)

### Exporting named volumes

```bash
# one volume → one tarball (container stopped first for databases)
docker compose -f /volume1/docker/retro-gaming/docker-compose.yaml stop romm-db
docker run --rm -v romm_db:/data:ro -v /volume1/backups/volumes:/out alpine \
  tar czf /out/romm_db-$(date +%F).tgz -C /data .
docker compose -f /volume1/docker/retro-gaming/docker-compose.yaml start romm-db
```

For MariaDB or Postgres, a logical dump is even better, and it doesn't need downtime:

```bash
docker exec romm-db sh -c 'mariadb-dump -uroot -p"$MARIADB_ROOT_PASSWORD" --all-databases' | gzip > /volume1/backups/romm-$(date +%F).sql.gz
```

### Worked example: nightly config backup with restic

[restic](https://restic.net) makes encrypted, de-duplicated, versioned backups to a USB disk, another NAS, or cloud storage (Backblaze B2, S3, …). Only changes are uploaded each night.

**One-time setup**

```bash
# 1. a password file only root can read
sudo mkdir -p /root/.restic && sudo chmod 700 /root/.restic
openssl rand -base64 32 | sudo tee /root/.restic/password >/dev/null
sudo chmod 600 /root/.restic/password
# ⚠ Store this password in your password manager too. Without it the backup is useless.

# 2. create the repository (example: USB disk mounted at /mnt/@usb/sdX1)
sudo docker run --rm -v /root/.restic:/pw:ro -v /mnt/@usb/sdX1/restic:/repo \
  restic/restic -r /repo --password-file /pw/password init
```

**The script** (`/volume1/docker/_backup/backup.sh`):

```bash
#!/usr/bin/env bash
# Nightly backup of everything that is hard to recreate. Media is NOT included.
#   -e  stop on any error          -u  unset variable = error
#   -o pipefail  a pipeline fails if ANY command in it fails. Without it,
#   `docker exec db-dump | gzip` "succeeds" with an empty file when the dump fails.
set -Eeuo pipefail
trap 'echo "$(date +%F) BACKUP FAILED at line $LINENO" >&2' ERR

DEST=/mnt/@usb/sdX1                 # the backup disk's mount point
STAGE=/volume1/backups/stage
STAMP=$(date +%F)

# 0) Preflight: is the backup disk really mounted? If not, $DEST is just an empty
#    folder on the NAS, and "backing up" into it would silently fill the NAS instead.
mountpoint -q "$DEST" || { echo "ERROR: $DEST is not mounted" >&2; exit 1; }
rm -rf "$STAGE" && mkdir -p "$STAGE/volumes"

# A dump that is suspiciously small is treated as a failure, not a backup.
check_dump() { # $1 = file
  local size; size=$(stat -c %s "$1")
  [ "$size" -gt 1024 ] || { echo "ERROR: $1 is only $size bytes" >&2; exit 1; }
  gzip -t "$1"
}

# 1) Databases: logical dumps are the copy that is guaranteed consistent
docker exec romm-db sh -c 'mariadb-dump -uroot -p"$MARIADB_ROOT_PASSWORD" --all-databases --single-transaction' \
  | gzip > "$STAGE/volumes/romm.sql.gz"
check_dump "$STAGE/volumes/romm.sql.gz"

# Postgres: repeat for each Postgres container you run (name from `docker ps`)
# docker exec <app>-db-1 sh -c 'pg_dumpall -U "$POSTGRES_USER"' | gzip > "$STAGE/volumes/<app>-pg.sql.gz"
# check_dump "$STAGE/volumes/<app>-pg.sql.gz"

# Named volumes → tarballs
for v in romm_resources dispatcharr_dispatcharr_data mytabs_data soulsync_database; do
  docker run --rm -v "$v":/data:ro -v "$STAGE/volumes":/out alpine tar czf "/out/$v.tgz" -C /data .
done

# 2) Everything in /volume1/docker + the staged dumps → restic
restic() {
  docker run --rm -v /root/.restic:/pw:ro -v "$DEST/restic":/repo \
    -v /volume1/docker:/src/docker:ro -v "$STAGE":/src/stage:ro \
    restic/restic -r /repo --password-file /pw/password "$@"
}
restic backup /src --tag nightly \
  --exclude '*/logs/*' --exclude '*/Cache/*' --exclude '*/cache/*' \
  --exclude '*/MediaCover/*' --exclude '*/transcode*' \
  --exclude '/src/docker/*/Library/Application Support/Plex Media Server/Cache'

# 3) Keep 7 daily, 4 weekly, 6 monthly snapshots
restic forget --prune --keep-daily 7 --keep-weekly 4 --keep-monthly 6

# 4) Verify the repository itself (reads 5% of the data each night, so all of it monthly-ish)
restic check --read-data-subset=5%

date +%s > "$DEST/last-backup-ok"     # for an age check: alert if this is older than ~2 days
echo "$STAMP backup OK"
```

> **SQLite apps (the \*arrs, Komga, Bazarr…)** are copied while running. That's usually fine, but the
> guaranteed-good copy is each app's own scheduled backup: **System → Backup** in Sonarr/Radarr/Prowlarr/Bazarr
> writes a zip into `config/Backups/` weekly, and restic picks those up. Restore from those zips first.

**Schedule it.** Either use the **UGOS Task Scheduler** (if your UGOS version has one) or root's crontab:

```bash
sudo crontab -e
# 03:30 every night, log to a file
30 3 * * * /volume1/docker/_backup/backup.sh >> /volume1/backups/backup.log 2>&1
```

For off-site, run the same script a second time with a B2 or S3 repository (`-r b2:bucket-name:homeserver` plus `B2_ACCOUNT_ID` / `B2_ACCOUNT_KEY` passed as environment variables).

### Simple alternative: rsync to a USB disk

No versioning and no encryption, but better than nothing:

```bash
rsync -a --delete \
  --exclude='*/logs/' --exclude='*/Cache/' --exclude='*/MediaCover/' \
  /volume1/docker/ /mnt/@usb/sdX1/docker-backup/
```

### The restore drill (do this once a quarter)

A backup you've never restored is just a hope. Practise on one small app, Maintainerr, whose whole state is the
`./maintainerr` folder:

1. Stop just that container: `docker stop maintainerr`
2. Move the live data aside: `mv /volume1/docker/servarr/maintainerr /volume1/docker/servarr/maintainerr.bak`
3. Restore it into a scratch folder **on the host** (not inside the restic container, which is deleted on exit):
   ```bash
   sudo mkdir -p /volume1/restore-test
   sudo docker run --rm -v /root/.restic:/pw:ro -v /mnt/@usb/sdX1/restic:/repo -v /volume1/restore-test:/restore \
     restic/restic -r /repo --password-file /pw/password \
     restore latest --include /src/docker/servarr/maintainerr --target /restore
   sudo cp -a /volume1/restore-test/src/docker/servarr/maintainerr /volume1/docker/servarr/
   ```
4. `docker start maintainerr`, open it, and check your rules are all there.
5. If they are: delete `maintainerr.bak` and `/volume1/restore-test`. If not: `mv maintainerr.bak maintainerr` and
   fix the backup. Write down how long the restore took.

> Apps that keep data in a **named volume** (RomM's database, MyTabs, Dispatcharr) are restored from the
> tarballs/dumps made in step 1 of the backup script, not from `/volume1/docker`.

### UGOS snapshots

UGOS can snapshot volumes that use a snapshot-capable filesystem. This array is **ext4**, which doesn't support snapshots, so there's no snapshot safety net today. If the pool is ever rebuilt, consider **Btrfs** for the docker/config share. Snapshots make "undo yesterday's mistake" instant, but they still *aren't* a backup, because they sit on the same disks.

---

## Disk health (SMART)

The disks are four 20 TB HDDs plus NVMe SSDs. Check their health:

- **UGOS web UI**: *Storage → Hard drives → each drive → S.M.A.R.T.* Schedule a **quick test weekly** and an **extended test monthly**. The extended test on a 20 TB drive takes over a day.
- **Command line** (needs sudo):
  ```bash
  sudo smartctl -H /dev/sda                # PASSED / FAILED
  sudo smartctl -A /dev/sda | grep -E 'Reallocated|Pending|Uncorrectable|CRC'
  cat /proc/mdstat                         # RAID state: [UUUU] = all 4 disks healthy
  ```

Watch these raw values. Any non-zero value that **keeps growing** means it's time to buy a replacement disk:

| Attribute | Meaning |
|---|---|
| `Reallocated_Sector_Ct` | Bad sectors the drive has already swapped out |
| `Current_Pending_Sector` | Sectors it can't read right now |
| `Offline_Uncorrectable` | Sectors it gave up on |
| `UDMA_CRC_Error_Count` | Usually a cable or backplane issue, not the disk itself |

If `/proc/mdstat` ever shows `[UUU_]`, a disk has dropped out. **Stop all heavy jobs** (Tdarr, big downloads) until the replacement disk has finished rebuilding.

---

## Monthly maintenance checklist

Copy this into an issue each month:

```markdown
- [ ] `df -h /volume1` — below 85% used?
- [ ] `cat /proc/mdstat` shows [UUUU]; UGOS shows all drives healthy
- [ ] SMART: no growing Reallocated / Pending counts
- [ ] `docker ps --filter health=unhealthy` is empty (glances is a known false alarm, see [10](10-dashboard.md))
- [ ] Backup log shows a success every night this month
- [ ] Quarterly: restore drill done
- [ ] Update one stack at a time (pull → up -d → check), note anything that broke
- [ ] `docker image prune -f`
- [ ] UGOS system update available? (read the notes; update when you have time to fix things)
- [ ] gluetun still has a forwarded port: `cat /volume1/docker/servarr/gluetun/forwarded_port`
- [ ] Tailscale: every device you expect is listed; no unknown devices
- [ ] Sync any changed compose files back into this repo (below)
```

---

## Keeping this repo in step with the NAS

This repo is a **sanitised mirror**: same structure, no secrets, no identifying details.

### NAS → repo (after you change something on the NAS)

```bash
# on your Mac, from the repo root
scp -P <ssh-port> <your-user>@my-nas:/volume1/docker/servarr/docker-compose.yaml /tmp/servarr.yaml
diff -u stacks/servarr/docker-compose.yaml /tmp/servarr.yaml | less
```

1. Copy **only the changes** into `stacks/servarr/docker-compose.yaml`.
2. Replace anything real with variables or placeholders: LAN IPs → `${LAN_IP}`, Tailscale IPs and names → `100.x.y.z` / `my-nas.your-tailnet.ts.net`, time zone → `${TZ}`, tokens → `${VAR}`.
3. If you added a new variable, add it to that stack's `.env.example` **with a fake value**.

### Repo → NAS (when trying a change from the guide)

```bash
scp -P <ssh-port> stacks/servarr/docker-compose.yaml <your-user>@my-nas:/volume1/docker/servarr/docker-compose.yaml.new
ssh -p <ssh-port> <your-user>@my-nas
cd /volume1/docker/servarr
diff docker-compose.yaml docker-compose.yaml.new     # review!
cp docker-compose.yaml docker-compose.yaml.bak-$(date +%F)
mv docker-compose.yaml.new docker-compose.yaml
docker compose config -q && docker compose up -d     # `config -q` validates first
```

### Always run the leak check before committing

[`scripts/check-leaks.sh`](../scripts/check-leaks.sh) scans every file for real-looking IPs, tailnet names, emails, tokens and coordinates. It also checks your personal deny-list, `scripts/denylist.local` (git-ignored, one real value per line: your LAN IP, tailnet name, hostname, city, usernames…).

```bash
./scripts/check-leaks.sh          # ✓ No leaks found.  — or a list of what to fix
```

To make it run automatically before every commit:

```bash
ln -s ../../scripts/check-leaks.sh .git/hooks/pre-commit
```

Now `git commit` refuses to go through while anything leaks. If it flags a *placeholder* by mistake, add that pattern to the `ALLOW` line in the script. Don't bypass the hook.

---

## Further reading

- Docker Compose CLI: https://docs.docker.com/compose/reference/
- restic docs: https://restic.readthedocs.io
- Diun (update notifications): https://crazymax.dev/diun/
- Backblaze on SMART stats: https://www.backblaze.com/blog/what-smart-stats-indicate-hard-drive-failures/
- Next: [14 · Troubleshooting](14-troubleshooting.md)
