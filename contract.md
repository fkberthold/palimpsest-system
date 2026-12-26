# palimpsest — Interface Contract

**Version 10, 2026-12-26.** Supersedes v9 entirely. See §8 for what changed and why.

**This is the source of truth.** Both the NixOS configuration and the container stack are built against it. Neither agent may change a value here; if an agent believes a value is wrong, it stops and tells me. Amendments are made by me, in this file, and handed to both sessions — that is how v2 came to exist.

Everything in this file is something *both* halves need to agree on. Anything only one half cares about does not belong here.

---

## 0. Repositories

Three repos, split by layer rather than by tooling.

| Repo | Checkout | Owns |
|---|---|---|
| `palimpsest-system` | `/opt/palimpsest-system` | NixOS config: boot, drivers, users, filesystems, networking, firewall, the systemd unit that runs the stack |
| `palimpsest-stack` | `/opt/palimpsest-stack` | `compose.yaml`, `.env.example`, application-level configuration |
| `palimpsest-minecraft` | `/opt/palimpsest-minecraft` | The Minecraft server's `compose.yaml`, its backup and upgrade scripts, and its web panel |

`palimpsest-minecraft` is a second application layer beside the stack, not part of it. It's kept separate so a bad game-server upgrade can't touch the media services. The boundary rules below apply to it the same way they apply to `palimpsest-stack`.

**The boundary is hard.** A session working in one repo does not edit the other. If the stack needs a firewall port opened or a UID changed, it stops and says so — it does not reach into `palimpsest-system`. This is deliberate: these sessions run with permissions skipped, and a boundary that an agent cannot cross is worth more than the convenience of crossing it.

Named by layer, not technology. If the container runtime changes, `palimpsest-stack` is still the right name.

**Naming convention.** Machines in this household take folkloric, mythic, or literary names, avoiding deities. `palimpsest` — a manuscript scraped clean and written over, the earlier text still faintly legible underneath — names a gaming laptop given a second life. Future machines follow the same scheme, and their repos follow the same `<host>-system` / `<host>-stack` split.

**This contract lives in `palimpsest-system`,** which is authoritative — it implements most of the values. `palimpsest-stack` gets a copy for authoring reference only. **At runtime, the stack reads the live system, never the copy:** `id media`, `getent group render`, `findmnt /data`. Copies drift; the running system cannot. That is what §7 is for.

Each repo carries a `CLAUDE.md` at its root describing that layer's architecture, its contract values, what is deliberate versus incidental, and known-fragile areas — so a future debugging session starts oriented instead of re-deriving it, and knows which values are not its to change.

**Not in git, in either repo:**

- `.env` and any file containing a credential
- `/opt/palimpsest-stack/<appname>/` — per-app runtime state. These directories sit inside the stack checkout but are *not* source: they hold databases, generated API keys, and cross-service tokens. Gitignore them explicitly.
- `hardware-configuration.nix` is generated per-machine; commit it, but note in `NOTES.md` that it is machine-specific and not portable.
- **No pre-contract design docs.** `x17r2-jellyfin-build.md` predates this contract and contradicts it — UID 1000, `/opt/stack`, wrong tmpfs ownership. Delete it from both repos. Anything worth keeping from it already lives in each repo's `NOTES.md`.

Because we use flakes, `palimpsest-system` does **not** need to live at `/etc/nixos`:

```bash
nixos-rebuild switch --flake /opt/palimpsest-system#palimpsest
```

## 1. Identity

| Thing | Value | Set by | Consumed by |
|---|---|---|---|
| Admin user | `frank`, UID 1000 | NixOS | — |
| Service account | `media`, UID **1500** | NixOS | compose `PUID` |
| Service group | `media`, GID **1500** | NixOS | compose `PGID` |
| Render group | `render`, GID **303** (pinned explicitly, not inherited) | NixOS | compose `group_add` |
| Umask | `002` | — | compose `UMASK` |

The admin user takes 1000 because NixOS assigns it to the first normal user. The service account must therefore be elsewhere; 1500 is chosen to be clearly outside the normal-user range.

Containers run as `1500:1500` with supplementary group `303`. Every container in the stack uses the same values — no per-service variation. The *mechanism* varies by image family (LinuxServer images take `PUID`/`PGID`; Jellyfin and Jellyseerr take `user:`), but the identity does not.

## 2. Filesystem

| Path | What | Created by |
|---|---|---|
| `/data` | Single mountpoint. **All media and download paths live under it.** | NixOS `fileSystems` |
| `/data/media/{movies,tv}` | Jellyfin libraries | NixOS tmpfiles |
| `/data/torrents/{movies,tv}` | Torrent download target | NixOS tmpfiles |
| `/data/usenet/{incomplete,complete}` | Usenet download target | NixOS tmpfiles |
| `/data/transcode` | tmpfs, 8 GB | NixOS `fileSystems` |
| `/opt/palimpsest-stack` | Compose file and per-app config subdirectories | NixOS tmpfiles |
| `/srv/minecraft/server` | Minecraft world, plugins and server config, on the root filesystem | NixOS tmpfiles |
| `/opt/palimpsest-minecraft` | Minecraft compose file and scripts | NixOS tmpfiles |
| `/data/backups/minecraft` | Minecraft backups: the restic repository and the drive marker | NixOS tmpfiles (the marker file is created by hand) |
| `/srv/voltline` | The Voltline web page and its last five versions, on the root filesystem | NixOS tmpfiles |

All of the above owned `media:media`, mode `0775`.

**`/srv/minecraft` sits outside `/data` on purpose.** The world is small (about 5 GB in November 2026) and wants the NVMe, while `/data` is moving to a USB hard drive. Keeping it on the root filesystem also means the game doesn't depend on that drive. Nothing hardlinks into it, so the single-filesystem rule doesn't apply.

**The Minecraft backups live on the `/data` drive, and the world doesn't.** The world is on the NVMe (`/srv`) and its backups are on the USB hard drive, so losing either disk alone loses nothing. The backup folder carries a marker file, `.mc-backup-drive`. The backup job refuses to run without it. If `/data` fails to mount, tmpfiles can still create `/data/backups/minecraft` on the root disk, and the missing marker is what stops restic writing a new repository there.

**`/data` is a single filesystem and must stay that way.** The automation tools hardlink between `/data/torrents` and `/data/media`; a second mountpoint anywhere inside `/data` breaks that silently. The tmpfs at `/data/transcode` is the sole exception and nothing hardlinks into it.

Containers mount `/data` as `/data` — identical path inside and out. No per-service remapping, no `/downloads` or `/movies` aliases.

## 3. Container execution

| Thing | Value |
|---|---|
| Runtime | Docker |
| Compose file | `/opt/palimpsest-stack/compose.yaml` — a **plain file**, not in the Nix store |
| Per-app config | `/opt/palimpsest-stack/<appname>/` bind-mounted to the container's `/config` |
| Boot behavior | systemd unit runs `docker compose up -d`; `down` on stop |
| Unit ordering | `After=docker.service network-online.target`, plus `Wants=network-online.target` |
| Unit mount deps | `RequiresMountsFor=/data /data/transcode /opt/palimpsest-stack` |
| Unit start precondition | a **global-scope IPv4 address** must exist before the unit starts — see below |
| Unit type | `oneshot` with `RemainAfterExit=yes` |
| Unit restart policy, while shipped disabled | **None.** Per-container `restart: unless-stopped` handles recovery. |
| Unit restart policy, once enabled at boot | `Restart=on-failure`, `RestartSec=30`, `StartLimitIntervalSec=600`, `StartLimitBurst=5` |
| Enabled at boot | **No, initially.** Ships disabled; I enable it once the stack works. |

**The Minecraft unit is a copy of this one** with two substitutions. Its compose file is `/opt/palimpsest-minecraft/compose.yaml`, and its mount deps are `RequiresMountsFor=/opt/palimpsest-minecraft`. It does not require `/data`, which also holds the backups. The game should run with that drive unplugged, and the backup job's marker check covers that case instead.

The compose file stays outside the Nix store deliberately: it is the thing that changes most often, and requiring a `nixos-rebuild` per tweak would make the iteration loop miserable. It lives in its own git repo.

**`/data/transcode` is in `RequiresMountsFor` for a specific reason.** If the tmpfs fails to mount, the directory beneath it still exists with correct ownership, so Jellyfin would silently transcode to the NVMe instead of RAM. That is exactly the write-wear this design exists to prevent, and nothing else catches it.

**The restart policy changes when the unit is enabled at boot, and this is not a contradiction.** The "no restart" rule exists so that systemd does not fight Docker over *already-running* containers — that is what per-container `restart: unless-stopped` is for. It says nothing about a unit that failed to start at all, which is a different failure with no other recovery path: a slow tailnet at boot would otherwise leave the stack down until someone noticed. `Restart=on-failure` with a 30s gap covers that, and `StartLimitBurst=5` over ten minutes means a genuinely broken stack gives up and stays failed instead of looping. While `enableAtBoot` is `false`, no restart policy is set at all — a hand-started unit should fail in front of you.

**Waiting for an address is a start precondition, not just ordering.** Every published port binds an explicit address (§5.2), and Docker cannot bind an address that does not yet exist. At boot there is a window where the link is up but DHCP has not returned a lease. `network-online.target` is necessary but insufficient — on NixOS it is weaker than it sounds and does not guarantee a lease. The unit needs a bounded `ExecStartPre` poll (60s is ample) that **fails** on timeout.

The poll must match on **global scope**, which excludes loopback and link-local `169.254.0.0/16`. Link-local is precisely what a *failed* DHCP negotiation leaves behind, and treating it as success would defeat the check. Failing loudly produces one clear journal line; succeeding anyway produces a half-started stack and a confusing morning.

## 4. Hardware passthrough

| Thing | Value |
|---|---|
| Transcode device | `/dev/dri` — passed to the Jellyfin container only |
| VAAPI device node | `/dev/dri/renderD128`, group-owned by `render` (303) |
| Driver | Intel iHD (`intel-media-driver`); **not** legacy i965 |
| Transcode temp path | `/data/transcode`, mounted into Jellyfin as `/transcode` |
| NVIDIA | Not installed, not configured. dGPU stays in D3cold. |

## 5. Network exposure

### 5.1 Policy

The **Enforced by** column is not commentary. It is the difference between a rule that constrains traffic and a rule that is never consulted — see §5.2.

| Port | Service | Reachable from | Enforced by |
|---|---|---|---|
| 22/tcp | SSH | LAN only | Host firewall (sshd binds on the host) |
| 8096/tcp | Jellyfin | LAN only, **plus the internet later via §5.3** | Host firewall (host networking) |
| 1900/udp, 7359/udp | Jellyfin client auto-discovery | LAN only | Host firewall (host networking) |
| 5055/tcp | Jellyseerr | LAN only | **Bind address** (Docker-published) |
| 6767/tcp | Bazarr | LAN only | **Bind address** (Docker-published) |
| 7878/tcp | Radarr | LAN only | **Bind address** (Docker-published) |
| 8080/tcp | qBittorrent WebUI (published by gluetun) | LAN only | **Bind address** (Docker-published) |
| 8081/tcp | SABnzbd | LAN only | **Bind address** (Docker-published) |
| 8989/tcp | Sonarr | LAN only | **Bind address** (Docker-published) |
| 9696/tcp | Prowlarr | LAN only | **Bind address** (Docker-published) |
| 11011/tcp | Cleanuparr | LAN only | **Bind address** (Docker-published) |
| 25565/tcp | Minecraft | **Internet**, via a standing router forward (§5.3) | Host firewall (host networking) |
| 8765/tcp | Minecraft web panel | LAN only | Host firewall (host networking) |
| 25575/tcp | Minecraft RCON | Loopback only | Host firewall (no rule, so default-deny drops it) |

Firewall default-deny inbound. LAN means RFC1918 only.

**There is no VPN in this design, and that is deliberate.** This server exists so that a family member outside the house can watch it on a **Roku**, which has no Tailscale or WireGuard client. A VPN-based access model cannot serve the requirement, so it was removed rather than kept as decoration. Remote access is §5.3.

**Everything is LAN-reachable, including the admin UIs.** With no tailnet there is nowhere else to put them. They are bounded by their bind address (§5.2), not by the firewall, and they are not exposed beyond the LAN.

**Discovery is UDP and does not run on 8096.** Host networking lets Jellyfin *send* discovery traffic; inbound probes from LAN clients still have to be allowed, or auto-discovery silently does not work and every client has to be pointed at an IP by hand.

### 5.2 Docker bypasses the host firewall — bind addresses are the enforcement

**This is the rule that makes §5.1 real rather than decorative. Read it before writing a firewall rule or a port mapping.**

Docker publishes ports by DNAT in `PREROUTING`. The destination address is rewritten to the container before the packet reaches `INPUT`, so published-port traffic **never enters the chain where the host firewall lives**. A host-firewall rule naming a Docker-published port is not wrong — it is never consulted.

Two consequences, and the second one is the one that catches people:

1. For anything Docker publishes, **the bind address is the only enforcement.** A socket bound to this machine's LAN address is not listening on anything else, firewall or no firewall — and one bound to `0.0.0.0` is listening on everything, firewall or no firewall.
2. **`0.0.0.0` is never an acceptable bind address in this stack** — not even for a service that is *supposed* to be LAN-reachable. Publishing on `0.0.0.0` and expecting a host-firewall source rule to narrow it is the exact mistake this section exists to prevent: the rule passes review, passes a grep of the ruleset, and constrains nothing.

Therefore **every published port binds an explicit address**:

| Class | Bind | Services |
|---|---|---|
| Docker-published | `${BIND_ADDR_LAN}:<port>:<port>` | 5055, 6767, 7878, 8080, 8081, 8989, 9696, 11011 |
| Host-networked | not published by Docker; host firewall governs | 8096, 1900, 7359, 25565, 8765, 25575 |

`BIND_ADDR_LAN` **has no default.** It must be set to this machine's DHCP-reserved LAN address. If it is unset, the substitution yields an invalid port mapping and `docker compose` refuses to start — which is the correct failure: loud, immediate, at bring-up, rather than a service quietly listening on every interface. This is also why the stack unit must wait for an address (§3).

**Host-firewall rules exist only for host-networked services.** `INPUT` rules for 22, 8096, 1900 and 7359 are real and load-bearing. There is deliberately **no** `INPUT` rule for any Docker-published port: an inert rule that reads as protection is worse than no rule. If a service ever moves from Docker publishing to host networking, it needs a firewall rule added at that time. That is the only circumstance in which those rules should grow.

### 5.3 Internet exposure for the Roku — planned, not yet built

v1 through v3 said "nothing is port-forwarded from the router, ever." That was written before the actual requirement was on the table: an elderly family member watching via a Roku outside the house. VPN is not available to that client (§5.1), so a forwarded port is the only mechanism left. The risk is understood and accepted. This section constrains *how*, not *whether*.

| Rule | Value |
|---|---|
| Port forwarded at the router | **443/tcp** and **25565/tcp** standing. **8443/tcp** only during a break-glass window, deleted after use |
| Never forwarded | **22**, **8096**, **8765**, **25575**, and every Docker-published port |
| TLS | Terminated on `palimpsest` by a host-side reverse proxy (nginx + ACME), declarative in `palimpsest-system` |
| What 443 serves | Two names, told apart by SNI. `vvovv.duckdns.org` is Jellyfin. `voltline.vvovv.duckdns.org` is one static page, with a certificate of its own. Any other name, or none, gets a dropped handshake |
| Jellyfin's own port | Stays **8096, plaintext, LAN-only**. The proxy reaches it locally; the internet never does. |
| Stack's obligation | Jellyfin remains host-networked and **must not** be Docker-published |

**8096 must never be the forwarded port.** It is plaintext HTTP; forwarding it puts the viewer's password and every session token on the open internet in the clear. Jellyfin also has no rate limiting and no MFA, so it is not built to be the process answering the internet directly.

**The host firewall fails closed here, deliberately.** A forwarded packet arrives with its original public source address, so it matches no RFC1918 rule and is dropped. Switching on a forward at the router therefore cannot expose this machine by itself — internet exposure additionally requires a deliberate edit to a version-controlled file. That property is to be preserved.

**The Minecraft server is host-networked so this property holds.** Published through Docker, 25565 would bypass the host firewall (§5.2), and a router forward alone would expose it. Host-networked, it needs the forward *and* a committed firewall rule accepting 25565 from any source. All three Minecraft containers share the host's network: the game, the backup job and the panel. That lets the backup job and the panel reach RCON on `127.0.0.1:25575`, which no firewall rule ever opens. The panel binds `BIND_ADDR_LAN:8765` itself and is accepted from RFC1918 only. It controls Docker, so it must never be forwarded.

**Voltline adds no port and no process.** It's a browser game in a single HTML file that nginx hands out from `/srv/voltline`. It has no sign-in, so anyone with the address can play. It gets its own name so that its page can't read what Jellyfin keeps in the browser. The `voltline` repo is the source and copies the file in with `tools/deploy.sh`, so a new version needs no rebuild.

**Break-glass access to Jellyseerr.** Jellyseerr's standing posture is LAN-only. For occasional remote use, nginx serves it TLS-terminated on host-bound 8443 at all times, and the internet reaches that port only while a hand-made router forward exists. The forward is created for the occasion and deleted afterward. 5055 itself stays Docker-published and must never be forwarded: §5.2 gives it no host-firewall layer, so a forward to it would go live in plaintext with nothing on this machine consulted.

## 6. Secrets

No secret appears in either the Nix config or the compose file. Placeholders only, documented in each half's `NOTES.md`:

- WireGuard/VPN credentials for the download client — `.env`, gitignored
- Usenet provider and indexer credentials — entered in each app's web UI
- Any API keys the automation tools generate for each other — likewise

No password or key is baked into the Nix store, including placeholders: the store is world-readable.

## 7. Verification

The contract is satisfied when all of these pass on the real machine.

### 7.1 System layer — run before the stack exists

```bash
id media                                    # uid=1500 gid=1500
getent group render                         # gid 303
stat -c '%u %g %a' /data /opt/palimpsest-stack   # 1500 1500 775
findmnt -no SOURCE /data /data/media        # same source
mountpoint -q /data/transcode               # the tmpfs is actually mounted
stat -c '%g' /dev/dri/renderD128            # 303
vainfo | grep -c VAProfile                  # non-zero
touch /data/torrents/x && ln /data/torrents/x /data/media/x && echo HARDLINK OK
rm -f /data/torrents/x /data/media/x
```

`scripts/verify-contract` in `palimpsest-system` implements these.

### 7.2 Stack layer — run after bring-up

```bash
docker compose -f /opt/palimpsest-stack/compose.yaml config   # parses
```

**Hardlinking must be verified from inside a container, not just from the host.** The host check proves the filesystem allows it; only the in-container check proves the *volume mapping* preserves it, and that is where imports actually happen. Run it for `sonarr`, `radarr`, and `qbittorrent` — each has its own volume list and each can be wrong independently:

```bash
docker compose exec sonarr sh -c '
  touch /data/torrents/tv/.hltest &&
  ln /data/torrents/tv/.hltest /data/media/tv/.hltest &&
  stat -c "links=%h inode=%i" /data/torrents/tv/.hltest /data/media/tv/.hltest;
  rm -f /data/torrents/tv/.hltest /data/media/tv/.hltest'
```

Same inode, `links=2`. If this fails, stop — every import silently becomes a full copy, disk usage doubles, seeding breaks, and you find out months later.

**Bind addresses match §5.2.** On palimpsest — this is the check that would have caught the v2 defect:

```bash
ss -ltnp | awk '$4 !~ /^\[/ {print $4}' | sort -u
```

No listener on a Docker-published port may show `0.0.0.0:` or `*:`. Every one of the eight must appear on this machine's LAN address and nowhere else. A listener on `0.0.0.0` is the v2 defect returning.

**Exposure matches §5.1.** From a LAN host that is *not* on the tailnet:

```bash
nmap -Pn -p 22,5055,6767,7878,8080,8081,8096,8989,9696,11011,25565,8765,25575 <palimpsest-lan-ip>
```

All of them open except 25575, which must show filtered. Everything else is LAN-reachable by design. Note this scan says nothing about whether §5.2 is implemented correctly — a service bound to `0.0.0.0` and one bound to the LAN address look identical from the LAN. The `ss` check above is the one with teeth. To test §5.3, scan from **outside** the network: only 443 and 25565 may answer.

**The VPN tunnel actually carries torrent traffic:**

```bash
docker compose exec gluetun sh -c 'wget -qO- https://ipinfo.io/ip'
curl -s https://ipinfo.io/ip     # must differ
```

## 8. Changelog

### v10, 2026-12-26

1. **§2, `/srv/voltline`** holds the page nginx serves and the versions before it.
2. **§5.3, 443 serves a second name.** `voltline.vvovv.duckdns.org` is a static page. The router's forwards and the firewall don't change.

Amended at my direction, and the agent typed it.

### v9, 2026-11-28

1. **§2, the Minecraft backups move to `/data/backups/minecraft`.** They were on their own USB drive at `/mnt/mc-backup`. `/data` is now a 16 TB USB hard drive, and the world moved off it in v8, so the backups can sit there without sharing a disk with what they protect. The 1 TB SSD that held them is retired. The marker file and the backup job's check carry over unchanged, only the folder moves.
2. **§3, the Minecraft unit's note** now names `/data` as the backup location. The unit still doesn't require `/data`.

Amended at my direction, and the agent typed it.

### v8, 2026-11-27

1. **§2, the Minecraft world moves to `/srv/minecraft/server`.** It was `/data/minecraft/server`. `/data` is moving from the NVMe to a USB desktop hard drive, and there's no reason for a 5 GB game world to follow it onto a spinning disk. `/srv` is on the root filesystem, which stays on the NVMe. It's owned `media:media`, mode `0775`, like the rest.
2. **§3, the Minecraft unit no longer requires `/data`.** Its mount deps shrink to `/opt/palimpsest-minecraft`. A failed or unplugged media drive now stops the media stack and leaves the game running.

`/data` itself doesn't change. It still mounts by the label `palimpsest-data`, so moving it to the new drive needs no contract change. Amended at my direction, and the agent typed it.

### v7, 2026-10-12

1. **§5.1 and §5.2, Cleanuparr on 11011/tcp.** It's an eighth Docker-published service, LAN only and bound to `BIND_ADDR_LAN` like the other seven. It clears fake and stalled downloads out of qBittorrent and the Sonarr/Radarr queues, and its UI is the only way to configure it. As a Docker-published port it needs no firewall rule, and per §5.2 it must not get one.
2. **§7.2, the listener check counts eight**, and the LAN `nmap` scan includes 11011.

The system layer still lists seven Docker-published ports in two places, `scripts/verify-contract` and the port table comment in `modules/networking.nix`. Neither breaks anything, but both should name 11011 the next time that repo is worked on. Amended at my direction, and the agent typed it.

### v6, 2026-10-08

1. **§0, a third repo.** `palimpsest-minecraft` runs the Gremlinland Minecraft server beside the media stack, under the same boundary rules.
2. **§2, three new paths.** `/data/minecraft/server` and `/opt/palimpsest-minecraft` are owned `media:media` like the rest. `/mnt/mc-backup` is a separate USB drive mounted by UUID with `nofail`, and it carries a marker file the backup job checks.
3. **§3, a second unit** modeled on the stack's. It doesn't require the backup drive.
4. **§5.1 to §5.3, Minecraft is host-networked.** 25565 is forwarded from the internet, 8765 is LAN only, and RCON on 25575 is loopback only. The design first had 25565 Docker-published and forwarded. That breaks §5.3 twice over, since Docker-published ports are never forwarded and a router forward alone must not expose the box. Host networking keeps both rules intact. Amended at my direction, and the agent typed it.
5. **Header corrected.** It still read v4 after the v5 amendment.

### v5 — 2026-08-11

1. **§5.3 — break-glass forward for Jellyseerr.** The standing router state still forwards 443 alone. 8443 may be forwarded by hand for a window and deleted after, reaching Jellyseerr TLS-terminated on the host. 5055 stays never-forwarded: it is Docker-published, so the host firewall never sees it (§5.2), and forwarding it would ship the Jellyfin admin password in plaintext. Amended at my direction; the agent typed it.

### v4 — 2026-08-04

Tailscale is removed. The trigger was stating the actual requirement out loud: this server exists for a family member on a **Roku**, a device with no Tailscale or WireGuard client. Every version through v3 had built a remote-access design that the one user who needs remote access could not use. Nothing was wrong with the reasoning inside v3 — the premise was never checked against the client.

1. **§5.1 — no VPN; everything is LAN-reachable.** The seven Docker-published services move from `tailscale0`-only to LAN-only, still bounded by bind address rather than firewall. 41641/udp is gone with the daemon that needed it.
2. **§5.2 — `BIND_ADDR_TAILNET` deleted.** One bind address, `BIND_ADDR_LAN`, still with no default so an unset value fails at bring-up. Services are published once, not twice.
3. **§5.3 — new.** The port-forward ban is replaced with a constrained policy: 443 only, TLS terminated host-side, 8096 never forwarded, Jellyfin never Docker-published. The system layer's RFC1918 source matching means a router forward alone cannot expose the machine, and that property is now contractual.
4. **§3 — the start precondition is generalised, not deleted.** The bind race moved from the tailnet address to the LAN address; it did not go away. Now `After=docker.service network-online.target` plus a bounded poll for a global-scope IPv4, which correctly excludes the link-local address a failed DHCP leaves behind.
5. **§6 — the Tailscale auth key is no longer a secret to manage.**
6. **§7.2 — the `ss` and `nmap` checks updated** for a single LAN bind address, with a note that `nmap` from the LAN cannot distinguish a correct bind from `0.0.0.0`.

### v3 — 2026-08-04

v2 introduced a defect and both sessions implemented it faithfully, which is worth recording as its own lesson: a wrong contract propagates *because* both halves trust it. Neither agent erred.

1. **§5.2 — Jellyseerr's stated enforcement was wrong.** v2's table claimed LAN-published services were bounded by host-firewall source rules. §5.2's own opening paragraph explains why that cannot be true: Docker DNATs in `PREROUTING`, so a published port never reaches `INPUT`. The `tcp dport { 22, 8096, 5055 }` rule was therefore inert for 5055, `BIND_ADDR_LAN=0.0.0.0` left Jellyseerr listening on every interface, and both the verifier's port assertion and §7's `nmap` passed while proving nothing. Real exposure was unchanged — no inbound path exists to this host — but a documented mechanism that does not exist is worse over a five-year life than a known gap.
2. **§5.2 — `0.0.0.0` is now forbidden outright,** and services reachable from two places are published twice on two explicit addresses. `BIND_ADDR_LAN` loses its default so that an unset value fails loudly at bring-up instead of binding somewhere unintended.
3. **§5.1 — added an "Enforced by" column.** The v2 defect was possible because the enforcement mechanism was described a section away from the policy table. Now it is in the row.
4. **§5.2 — no `INPUT` rule for any Docker-published port.** 5055 comes out of the RFC1918 rule, and the verifier's assertion on it goes too. A check that passes while proving nothing is worse than no check.
5. **§3 — restart policy specified for the enabled-at-boot case.** `Restart=on-failure` with a bounded burst, so a slow tailnet at boot self-heals rather than leaving the stack down until someone notices. This does not conflict with per-container recovery; it governs a unit that failed to start, not containers that failed while running.
6. **§7.2 — added an `ss` listener check.** v2's checks could all pass with the defect present. This one cannot.

### v2 — 2026-08-04

Every change below originates in a conflict one of the two agent sessions found and **flagged instead of working around**. That was the correct behaviour and is why these are fixable here rather than discoverable in six months.

1. **§5.1 — Jellyseerr moved to LAN + tailscale0.** v1 confined the family-facing request UI to the tailnet, putting it out of reach of the family. Design error.
2. **§5.1 — DLNA/Jellyfin discovery ports added (UDP 1900, 7359), LAN only.** v1 justified host networking for Jellyfin by citing auto-discovery, then opened only TCP 8096, so discovery could not work. Flagged by the system session.
3. **§5.1 — UDP 41641 documented.** Opened by `services.tailscale.openFirewall`; an undocumented open port on a default-deny box. Flagged by the system session.
4. **§5.2 — new section on Docker's firewall bypass and bind-address policy.** Docker's DNAT publishing skips the `INPUT` chain, so v1's port scoping was decorative for every published service. Found by the stack session, which fixed it in its own layer; now promoted to a contract-level rule because both halves must agree on it. Introduces `BIND_ADDR_TAILNET` (default `127.0.0.1`, fails closed) and `BIND_ADDR_LAN`.
5. **§3 — `After=tailscaled.service` plus a bounded start precondition.** Consequence of (4): the stack binds a tailnet address that does not exist at early boot. Handed over by the stack session.
6. **§3 — `/data/transcode` added to `RequiresMountsFor`.** Without it, a failed tmpfs mount silently redirects transcoding to the NVMe.
7. **§7 — split into system and stack halves; added the in-container hardlink check, the LAN exposure scan, and the VPN egress check.** v1's checks all ran on the host and could pass while the container path mapping was broken.
8. **§0 — pre-contract design docs are not to be committed.** `x17r2-jellyfin-build.md` contradicts this contract and both sessions correctly ignored it; it should not survive to mislead a later one.
