# 00 · Hardware & OS

What the server is physically made of, how the storage is laid out, and how the operating system is set up
before any Docker work begins.

## At a glance

| Part | What's in it | Why it matters |
|---|---|---|
| **NAS** | UGREEN DXP4800 Plus (4-bay) | Small, quiet, low power, runs Docker natively |
| **CPU** | Intel Pentium Gold 8505 (5 cores / 6 threads, Alder Lake) | Has an Intel iGPU with **Quick Sync** → hardware video transcoding for Plex and Tdarr |
| **RAM** | 32 GB | Plenty for ~40 containers; Plex, Tdarr and databases are the hungry ones |
| **Data disks** | 4 × 20 TB enterprise HDDs | One storage pool, RAID 5 → ~55 TB usable |
| **System SSD** | 128 GB NVMe (built in) | UGOS itself + Docker's image store (`/overlay`) |
| **Extra SSD** | 4 TB NVMe (Samsung 990 PRO) | Spare: a good home for app data and local backups |
| **OS** | UGOS Pro (based on Debian 12 "bookworm") | Web UI for storage/users/apps, plus a normal Linux shell over SSH |

```mermaid
flowchart LR
    subgraph NAS["NAS"]
        direction TB
        SYS["128 GB NVMe<br/>UGOS + Docker images<br/>(/overlay)"]
        SSD["4 TB NVMe<br/>(unused)"]
        subgraph Pool["Storage pool 1 · RAID 5"]
            D1[(20 TB)] --- D2[(20 TB)] --- D3[(20 TB)] --- D4[(20 TB)]
        end
        Pool --> V1["/volume1 (ext4, ~55 TB)<br/>├─ docker/  ← stacks + app configs<br/>└─ Media/   ← the library"]
    end
```

## Storage layout

### RAID 5 in one paragraph

RAID 5 stripes data across all disks and stores one disk's worth of **parity**. Any *one* disk can die and
nothing is lost; you replace it and the array **rebuilds**. You get the capacity of N−1 disks (3 × 20 TB here).
Two failures at once, or one failure plus an unreadable sector during the rebuild, loses the array. With very
large disks the rebuild takes a long time, which is why bigger arrays usually use RAID 6 (two parity disks).

> **RAID is not a backup.** It protects against a disk failing, not against deleting a folder, a bad update
> corrupting a database, or the NAS dying. See [13 · Operations → Backups](13-operations.md).

### What lives where

```
/volume1/
├── docker/                    ← one folder per Compose stack
│   ├── servarr/
│   │   ├── docker-compose.yaml
│   │   ├── .env               ← secrets (never in git)
│   │   ├── sonarr/            ← Sonarr's config + database
│   │   ├── radarr/
│   │   └── ...
│   ├── plex-docker/
│   ├── dashboard/
│   └── ...
└── Media/                     ← the library, shared by every app
    ├── Movies/
    ├── TV Shows/
    ├── Anime/
    ├── Animation/
    ├── Animated Movies/
    ├── Anime Movies/
    ├── <Language> Movies/     ← one per extra language
    ├── <Language> Shows/
    ├── Music/
    ├── Comics/
    ├── Manga/
    ├── Games/roms/<platform>/
    ├── Torrents/              ← download area (same filesystem → hardlinks work)
    ├── clu_downloads/
    └── Transcode/             ← Tdarr scratch space
```

**Rule of thumb:** app *configuration* goes under `docker/<stack>/<app>`, *media* goes under `Media/`.
Keeping them separate makes backups simple: back up `docker/` nightly, and treat `Media/` as replaceable.

## Setting up UGOS from scratch

### 1. Create the storage pool

1. Open the UGOS web UI → **Storage Manager** → **Create storage pool**.
2. Select all data disks → choose the RAID level (RAID 5 for 4 disks today; consider RAID 6 if you can afford
   the capacity).
3. Create **Volume 1** on the pool, file system **ext4** (Btrfs if you want snapshots; see note below).

> **ext4 vs Btrfs:** Btrfs supports instant snapshots (great protection against "I deleted the wrong folder").
> This NAS uses ext4, so there are no snapshots; that's part of why off-NAS backups matter.

### 2. Create your user

1. **Control Panel → User** → create a personal admin user (don't use the default `admin` day to day).
2. Note your IDs; every container uses them so the files it creates belong to you:

```bash
id <your-user>
# uid=1000(<your-user>) gid=10(admin) groups=10(admin),100(users),121(docker),...
```

- `uid` → **PUID** (here `1000`)
- choose one group for **PGID**: `100` (`users`) is the usual choice for media files.

Put these in every stack's `.env`, and use the same values everywhere so every app's files have the same
owner.

### 3. Shared folders

**Control Panel → Shared Folder** → create `docker` and `Media` on Volume 1, and give your user read/write.

> **The ACL gotcha:** UGOS layers its own permission system (ACLs) on top of normal Linux permissions. A folder
> can look `777` to `ls -l` on the host and still be unreadable to a container running as a different user.
> Several compose files work around this (named volumes for MyTabs, `user: root` for a few tools). If a
> container says *permission denied* on a folder that looks open, this is almost always why. See
> [14 · Troubleshooting](14-troubleshooting.md).

### 4. Install Docker

**App Center → Docker** → install. This gives you the Docker engine, `docker compose`, and a basic web UI.
Everything in this repo is managed from the command line with Compose, which is more repeatable than clicking.

Add your user to the `docker` group (UGOS does this for admins) so you don't need `sudo`:

```bash
docker ps          # should list containers without "permission denied"
```

### 5. Enable SSH (key-only)

1. **Control Panel → Terminal → SSH** → enable, and pick a **non-standard port** (anything from 2000 to 65000).
2. From your computer, create a key if you don't have one, and copy it to the NAS:

```bash
ssh-keygen -t ed25519                         # on your computer, once
ssh-copy-id -p <ssh-port> <your-user>@192.168.1.50
ssh -p <ssh-port> <your-user>@192.168.1.50    # should log in with no password
```

3. Add a shortcut on your computer in `~/.ssh/config`:

```
Host nas
    HostName 192.168.1.50
    Port <ssh-port>
    User <your-user>
```

Now `ssh nas` is all you need.

4. Turn **off** password logins once keys work:

```bash
echo "PasswordAuthentication no" | sudo tee /etc/ssh/sshd_config.d/10-keys-only.conf
sudo systemctl reload ssh
# Test from a SECOND terminal before closing the first one!
```

### 6. Hardware transcoding (Quick Sync)

The iGPU shows up as `/dev/dri`. Check it exists:

```bash
ls -l /dev/dri
# card0  renderD128   ← renderD128 is what Plex/Tdarr/Tvheadend use
```

Containers get it with:

```yaml
    devices:
      - /dev/dri:/dev/dri
```

Plex needs a **Plex Pass** to use hardware transcoding. This CPU's iGPU can decode H.264, HEVC (incl. 10-bit)
and AV1, and encode H.264/HEVC, so it comfortably handles several simultaneous 4K → 1080p transcodes.

## Health checks for the hardware

| Check | How | How often |
|---|---|---|
| Disk health (SMART) | UGOS **Storage Manager → Disk → S.M.A.R.T.** → run a long test | Monthly |
| RAID scrub (find bad sectors early) | UGOS **Storage Manager → Storage pool → Data scrubbing** | Monthly / quarterly |
| Array status | `cat /proc/mdstat` → look for `[UUUU]` (all four disks **U**p) | Any time |
| Free space | `df -h /volume1` | Weekly. Keep under ~85% |
| Temperatures | UGOS dashboard, or Homepage's resource widget | When it's hot |

```bash
cat /proc/mdstat
# md1 : active raid5 sdc2[0] sdd2[3] sdb2[2] sda2[1]
#       ... [4/4] [UUUU]          ← healthy. [4/3] [UU_U] = one disk missing → act now
```

## Common problems

| Symptom | Likely cause | Fix |
|---|---|---|
| `docker: permission denied` | User not in the `docker` group | Log out and back in after adding the group, or use an admin user |
| Container can't read a folder that looks open | UGOS ACLs (see above) | Grant the folder to your user in **Shared Folder → Permissions**, or use a named volume |
| SSH stopped working after an update | UGOS rewrote `sshd_config` | Re-enable SSH in the UI; keep custom settings in `sshd_config.d/` |
| Plex transcodes in software (high CPU) | No `/dev/dri`, or no Plex Pass | See [05 · Plex](05-plex-and-requests.md) |
| `[UU_U]` in `/proc/mdstat` | A disk dropped out | Check SMART, replace the disk, let it rebuild, **don't** write heavily meanwhile |

## Further reading

- UGREEN NAS help centre: <https://nas.ugreen.com/>
- RAID levels explained: <https://en.wikipedia.org/wiki/Standard_RAID_levels>
- Backblaze drive failure statistics (why RAID 6 for big disks): <https://www.backblaze.com/cloud-storage/resources/hard-drive-test-data>
