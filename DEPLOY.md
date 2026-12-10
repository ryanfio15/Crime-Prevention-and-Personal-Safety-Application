# Deploying on a bare server — Linux or Windows

Three containers: `db` (PostGIS), `api` (FastAPI + the static frontend), `valhalla`
(street routing), plus nginx for TLS.

**The images are Linux containers.** That is the one fact that shapes the whole
Windows path: Windows cannot run them natively, so it runs them in a Linux
kernel it provides — WSL 2. Once that kernel is there, every command in
sections 2 to 6 is identical on both platforms, and only the runtime install
(section 1), the TLS choice (section 5) and the scheduler (section 7) differ.

Everything marked *(measured)* was executed on 2026-11-24 against a fresh clone
and a fresh database. Worth knowing which platform that run was on: **Docker
Desktop on Windows with a Linux engine**, not a provisioned Linux server — so
the figures below are Windows figures, and the Linux `apt` sequence in 1a was
executed separately in a clean `ubuntu:24.04` container. Neither was a real VM;
section 8 is the honest list.

## 1. Requirements and the container runtime

| | Runtime | TLS options | Status |
|---|---|---|---|
| **Linux server** (Ubuntu 24.04, or any distro with Docker Engine 25+) | Docker Engine, native | all four in section 5 | The intended target. `apt` sequence executed *(measured)*; systemd, firewall and certbot on a real host are not tested |
| **Windows Server 2022 / 2025** | WSL 2 + Docker Engine **inside** the distro | 5a only, and it needs a port forward (1b) | **Not executed.** Written from Microsoft's and Docker's documentation plus the Windows facts this project did measure. Treat it as a plan, not a transcript |
| **Windows 10 / 11 Pro** | Docker Desktop (WSL 2 backend) | 5a, or 5d behind an existing nginx | Where the *(measured)* run happened. Docker Engine 29.8.1, Compose v5.5.1, WSL 2 with Ubuntu *(measured on the dev host)* |

**Docker Desktop is not supported on Windows Server** — Docker's own
requirements say so in as many words ("not supported on server versions of
Windows, such as Windows Server 2019 or Windows Server 2022"). Do not plan
around it; use 1b, which installs the engine inside WSL and needs no Docker
Desktop at all.

Hardware and network, the same either way:

| | |
|---|---|
| CPU / RAM | 2 vCPU, 4 GB minimum. Valhalla is capped at 1.5 GB and the database asks for 256 MB of shared buffers. On Windows add ~1 GB for the WSL VM itself. |
| Disk | 25 GB. Image 322 MB *(measured)*; routing tiles 1.1 GB download, ~1.2 GB installed *(measured)*; per city roughly 230 MB of raw snapshots and 160 MB of database for a rolling year — Philadelphia at 38,076 incidents was 234 MB and 157 MB *(measured)*. Chicago and Los Angeles are several times that. |
| Network | Outbound HTTPS. The server pulls from six city open-data portals, `api.transitous.org`, `photon.komoot.io`, and GitHub for the tiles. |
| Ports | 80 and 443 inbound. Nothing else: the database, API and Valhalla publish on loopback only. |

Install the runtime for your platform below — **1a**, **1b** or **1c** — then
carry on at section 2, which is the same text whichever one you used.

### 1a. Linux

Ubuntu 24.04 LTS. Needs `sudo`. This exact sequence was run on a clean
`ubuntu:24.04` *(measured)*:

```bash
sudo apt-get update
sudo apt-get install -y ca-certificates curl gnupg git jq
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
  | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
sudo apt-get update
sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo apt-get install -y nginx certbot python3-certbot-nginx
```

`git` clones the repo, `curl` and `jq` are what the smoke check uses, `certbot`
issues the certificate. Everything else the application needs is inside the
image — no Python, no compiler, no PostgreSQL on the host. Skip the last line
if you are using the `proxy` container (5a) rather than host nginx.

Then go to section 2.

### 1b. Windows Server 2022 or 2025

The engine runs inside WSL, and so does everything else. Nothing in this
section needs Docker Desktop.

**1. Install WSL 2.** In an **administrator** PowerShell:

```powershell
wsl.exe --install          # enables the features, installs the kernel and Ubuntu
Restart-Computer
wsl --status               # confirm: Default Version: 2
```

Windows Server 2022 and 2025 (including Server Core on 2025) support that
one-line install. On Server 2019 the features have to be enabled by hand and a
distribution installed from a tarball — Microsoft's "Install Linux Subsystem on
Windows Server" page has that longer path.

**2. Turn on systemd in the distro**, so Docker runs as a service and the
containers' `restart: unless-stopped` policies mean something. Inside Ubuntu
(`wsl -d Ubuntu`):

```bash
sudo tee /etc/wsl.conf > /dev/null <<'EOF'
[boot]
systemd=true
EOF
```

Then from PowerShell, `wsl --shutdown`, and start the distro again. Without
this the distro has no init system, `systemctl` fails, and the Docker daemon
has to be started by hand on every boot.

**3. Size the VM and stop it idling out.** WSL gives its VM half the host's RAM
by default and shuts a distro down when it goes idle — fine for a laptop, wrong
for a server. In `%UserProfile%\.wslconfig` on the Windows side:

```ini
[wsl2]
memory=6GB
processors=4
localhostForwarding=true

[general]
instanceIdleTimeout=-1
```

`instanceIdleTimeout=-1` disables the automatic shutdown (the default is
15,000 ms of idle). `wsl --shutdown` afterwards to apply it.

**4. Install Docker Engine inside the distro** — the Ubuntu sequence from 1a,
run inside WSL, minus the nginx and certbot line. Then:

```bash
sudo systemctl enable --now docker
sudo usermod -aG docker "$USER"        # log out and back in for this to apply
docker run --rm hello-world
```

**5. Make it start with the machine.** A WSL distro does not run until
something starts it, and nothing starts it at boot on its own. Register a
Task Scheduler job that runs at **system startup**, as `SYSTEM`, with no
interactive login required:

```powershell
$action  = New-ScheduledTaskAction -Execute "C:\Windows\System32\wsl.exe" `
             -Argument "-d Ubuntu -u root -- /bin/sh -lc 'systemctl start docker && cd /srv/safety && docker compose up -d'"
$trigger = New-ScheduledTaskTrigger -AtStartup
Register-ScheduledTask -TaskName "safety stack" -Action $action -Trigger $trigger `
  -User "SYSTEM" -RunLevel Highest
```

That one task covers both halves — it starts the WSL VM and brings the stack
up. Docker's own restart policies handle everything after that.

**6. Get traffic from the internet into WSL.** This is the part with no Linux
equivalent, and the easiest thing to get wrong. In WSL's default NAT mode, a
port published inside the VM is reachable from the Windows host as
`localhost:<port>` but **not** from any other machine — so a browser on the
internet hitting the server's public IP on `:443` gets nothing, even with the
container listening and the firewall open.

Two ways out:

- **Mirrored networking**, if your build supports it (`networkingMode=mirrored`
  in `.wslconfig`; documented for Windows 11 22H2 and later, so verify it on
  your Server build before relying on it). WSL then shares the host's
  interfaces and a listener in the VM is a listener on the host. Nothing else
  to do.
- **A port proxy**, otherwise. The WSL VM's address changes on every restart, so
  this has to be re-applied at startup rather than set once:

  ```powershell
  $ip = (wsl -d Ubuntu -- hostname -I).Trim().Split()[0]
  netsh interface portproxy reset
  netsh interface portproxy add v4tov4 listenport=80  listenaddress=0.0.0.0 connectport=80  connectaddress=$ip
  netsh interface portproxy add v4tov4 listenport=443 listenaddress=0.0.0.0 connectport=443 connectaddress=$ip
  New-NetFirewallRule -DisplayName "safety http"  -Direction Inbound -Protocol TCP -LocalPort 80  -Action Allow
  New-NetFirewallRule -DisplayName "safety https" -Direction Inbound -Protocol TCP -LocalPort 443 -Action Allow
  ```

  Put the first four lines in a second startup task, after the one above.

Only 80 and 443 should be opened. The database, API and Valhalla publish on
loopback inside the VM and nothing outside needs them.

Then go to section 3, running every command **inside the distro**.

### 1c. Windows 10 or 11 Pro (Docker Desktop)

The dev-host path, and where the *(measured)* figures come from.

1. Install Docker Desktop with the WSL 2 backend. It needs Windows 10 22H2 or
   Windows 11 23H2+, Pro/Enterprise/Education, virtualisation enabled in the
   firmware, and 8 GB of RAM.
2. In Settings, enable **Start Docker Desktop when you sign in**, and give the
   WSL VM its memory in `%UserProfile%\.wslconfig` as in 1b step 3.
3. Install Git for Windows (brings `bash`, `curl`, `openssl`) and `jq`
   (`winget install jqlang.jq` — it is *not* part of Git for Windows).

Confirm, in Git Bash or PowerShell:

```bash
docker version --format '{{.Server.Version}} {{.Server.Os}}'   # 29.8.1 linux (measured)
docker compose version                                          # v5.5.1 (measured)
```

`{{.Server.Os}}` must say `linux`. If it says `windows`, Docker Desktop is in
Windows-container mode and none of these images will run — switch it back from
the tray icon.

**Docker Desktop starts at sign-in, not at boot.** On a machine that reboots
unattended the stack stays down until somebody logs in. That is the reason 1b
exists for anything you would call a server.

### Three Windows traps, on either Windows path

- **Line endings.** `docker-entrypoint.sh` must keep LF endings, or the image
  fails to start with `exec /usr/local/bin/docker-entrypoint.sh: no such file
  or directory` — the shell is looking for an interpreter called `/bin/sh\r`.
  `.gitattributes` in this repository forces LF on `*.sh` and `*.Dockerfile`,
  so a normal `git clone` is safe; a copy made by hand, or a file saved by a
  Windows editor, is not. Write `.env` with LF for the same reason — a trailing
  `\r` becomes part of the password.
- **Git Bash rewrites paths that look Unix-like.** `docker run -v /data/...`
  becomes `C:/Program Files/Git/data/...` before Docker sees it. Prefix the
  command with `MSYS_NO_PATHCONV=1` when passing container paths, or run it
  from PowerShell.
- **No `sudo`.** Drop it from every command in sections 2–7 when running in
  PowerShell with Docker Desktop. Inside WSL, keep it.

## 2. Clone and configure

Linux, or inside the WSL distro:

```bash
sudo mkdir -p /srv && cd /srv
sudo git clone https://github.com/ryanfio15/Crime-Prevention-and-Personal-Safety-Application.git safety
cd safety
sudo cp .env.example .env
sudo chmod 600 .env
```

On Windows with Docker Desktop, clone anywhere on an NTFS path you own
(`C:\srv\safety`) and skip `sudo` and `chmod`. Do **not** put the repository on
a `/mnt/c/...` path from inside WSL if you can avoid it: Docker builds that
cross the DrvFs boundary are several times slower.

Edit `.env`. One value is mandatory — the stack refuses to start without it:

```
POSTGRES_PASSWORD=<a long random string>
```

Generate one with `openssl rand -hex 32`, matching `.env.example`. **Hex, not
base64** — a `/` or `+` in a password has broken this deployment before. Worth
setting at the same time:

- `SOCRATA_APP_TOKEN` — free, from https://evergreen.data.socrata.com/signup.
  Optional, but the first backfill of four cities is where the anonymous
  throttle starts to bite.
- `ROUTING_CONTACT` — a URL or mailbox, sent in the User-Agent to Transitous and
  Photon, as both ask.

Leave `POSTGRES_HOST` and `VALHALLA_URL` alone. `docker-compose.yml` overrides
both for the API container; the values in `.env` are for tools run outside it.

## 3. Build and start the database and API

```bash
sudo docker compose build api
sudo docker compose up -d db
sudo docker compose run --rm api python -m safety.bootstrap
```

`bootstrap` is the whole first load in one command: it applies the 24 migrations,
loads the crosswalks and severity weights, enables the six cities, then backfills
a rolling year per city, loads the census population denominator and builds the
gold rollups in dependency order. Re-running it is safe.

**It is slow.** Philadelphia alone, at one month of backfill, took about three
minutes *(measured)*. A full twelve-month load of all six cities is hours, most
of it waiting on the city portals. Run it under `screen`/`tmux` on Linux or
inside WSL; from PowerShell, leave the window open — closing it kills the run.
Exit status is non-zero if any city was left unfinished; just run it again.

```bash
sudo docker compose up -d api
```

## 4. Install the routing tiles and start Valhalla

The tiles are not built on this server — a build needs ~4 GB RAM and ~6.5 GB
disk. GitHub Actions (`.github/workflows/valhalla-tiles.yml`) builds them monthly
and publishes a release tagged `valhalla-tiles-YYYYMMDD`.

**Linux.** `deploy/valhalla/fetch.sh` does the whole job:

```bash
sudo deploy/valhalla/fetch.sh
```

It picks the newest release, downloads the three assets, verifies them against
`SHA256SUMS`, smoke-tests every city by car, foot and bike in a throwaway
container on port 58003, and only then swaps `/srv/valhalla/current` and
restarts the live service. A build that fails either smoke test is rejected and
nothing live changes.

**Windows.** That script wants root, `/srv/valhalla`, an atomic symlink swap and
the Docker CLI — the symlink is the part that does not survive NTFS, so use the
plain downloader instead and point the mount at the directory it fills:

```bash
deploy/railway/fetch-tiles.sh /c/srv/valhalla/current
```

It needs `curl`, `jq` and `sha256sum` (all present in Git Bash and in WSL),
resolves the newest release the same way, and verifies the same `SHA256SUMS`.
Then set the mount in `.env`:

```
VALHALLA_DATA_DIR=C:/srv/valhalla/current
```

What you give up on that path is the pre-swap smoke test and the kept-previous
rollback. Check the service answers before trusting it (section 6). Inside WSL,
use a Linux path and `deploy/valhalla/fetch.sh` works normally.

Either way, start it:

```bash
sudo docker compose --profile routing up -d valhalla
```

Valhalla is behind a profile deliberately: a plain `docker compose up -d` never
starts it, and nothing about a deploy depends on routing. With it down, the map
and transit directions carry on and drive/walk/bike report themselves
unavailable.

## 5. nginx and TLS

Four ways; pick one. The right-hand column is what each needs from the host.

| | What it is | Platform |
|---|---|---|
| **5a** | The `proxy` container — nginx and certbot from this compose file | **Any Docker host, including Windows.** The only self-contained option, and the only one for Windows Server |
| **5b** | nginx on the host, certbot's nginx plugin | **Linux only** (needs systemd and `certbot --nginx`) |
| **5c** | Another machine on the LAN holds TLS and proxies here | Either; the app machine runs no nginx |
| **5d** | A path prefix inside someone else's vhost, `https://host/safety/` | Either, where that vhost already exists. **This is what is deployed** |

5a and 5c are mutually exclusive in practice: whichever machine holds the
router's `:80`/`:443` forward is the edge, and there is only one forward.

### 5a. The `proxy` container (any Docker host)

Set `PUBLIC_HOST` and `ACME_EMAIL` in `.env`. `PUBLIC_HOST` is a **bare
hostname** — no scheme, port or path — and it must already resolve to this
network's public IP, with `:80` and `:443` forwarded to **this** machine (on
Windows Server, that means the port proxy in 1b step 6 as well).

Issue the certificate first — nginx will not load a config whose
`ssl_certificate` file is missing, so the proxy cannot start before this. The
proxy must be down so certbot can bind `:80` itself:

```bash
docker compose --profile public run --rm --service-ports certbot \
  certonly --standalone -d "$PUBLIC_HOST" \
  --email "$ACME_EMAIL" --agree-tos --no-eff-email
docker compose --profile public up -d proxy
```

Renewal, with the proxy up, over the webroot both containers share:

```bash
docker compose --profile public run --rm certbot renew --webroot -w /var/www/certbot
docker compose --profile public exec proxy nginx -s reload
```

Certificates last 90 days and **nothing here schedules that** — section 7 has
the cron entry and the Task Scheduler equivalent. It is the one part of this
deploy that is not in the repository.

`proxy` is the only service published beyond loopback. `db`, `api` and
`valhalla` stay on `127.0.0.1`; do not change them to `0.0.0.0`.

Two settings have to agree, or the rate limits key on the proxy instead of the
visitor and everyone shares one bucket: the proxy's fixed address on the `edge`
network (`172.28.0.2`) and `api`'s `FORWARDED_ALLOW_IPS`. Change them together.

If something else fronts this proxy, uncomment the `set_real_ip_from` block in
`deploy/nginx/safety-proxy.conf.template` and name that machine, for the same
reason.

### 5b. Host nginx (Linux only)

```bash
sudo cp deploy/nginx/safety.conf /etc/nginx/sites-available/safety
sudo ln -sf /etc/nginx/sites-available/safety /etc/nginx/sites-enabled/safety
sudo rm -f /etc/nginx/sites-enabled/default      # else it wins on port 80
sudo sed -i 's/ryanfioserver\.ddns\.net/<your-domain>/g' /etc/nginx/sites-available/safety
```

The file as committed already carries the `listen 443 ssl` lines and certificate
paths certbot added on the original host. For a new domain, strip the
Certbot-managed lines and the second `server` block first, then let certbot add
its own:

```bash
sudo nginx -t
sudo systemctl reload nginx
sudo certbot --nginx -d <your-domain>
```

certbot adds TLS and the 80→443 redirect in place. Run it *after* the file is
installed, not before.

What that config does beyond proxying: rate limits `/api/v1/cells` to 2 r/s
(burst 10) and everything else under `/api/v1/` to 10 r/s (burst 20), caps
concurrent connections per address at 20, and gzips JSON. The API has no
authentication, so these limits are the only thing between a stranger and a
repeated full-city layer build. Keep them.

There is no Windows equivalent of this section. `certbot --nginx` edits a
systemd-managed nginx; neither exists on Windows. Use 5a.

### 5c. Another machine on the LAN fronts this one

For when the public hostname's port forward already points at a *different*
machine — one that holds a working certificate — and the app now runs here. That
machine stays the public edge and reverse-proxies across the LAN; this machine
runs no nginx and terminates no TLS, so there is nothing to issue or renew here.

Both machines have to be on for the site to answer, and the LAN hop is plain
HTTP, so it is only as private as the network.

**On this machine.** In `.env`:

```
API_BIND=0.0.0.0                   # publish the API off loopback
TRUSTED_PROXY_IP=<the front machine's LAN address>
```

Then restrict the port to the front machine and apply.

Linux:

```bash
sudo ufw allow from <front machine's LAN address> to any port 8000 proto tcp
```

Windows, in PowerShell as Administrator — without this, every device on the LAN
can reach an unauthenticated API:

```powershell
New-NetFirewallRule -DisplayName "safety api from proxy" -Direction Inbound `
  -Protocol TCP -LocalPort 8000 -RemoteAddress <front machine's LAN address> `
  -Action Allow
```

Two things about Windows Firewall decide whether that rule does anything:

- **Allow rules are OR'd, never ANDed.** Adding a narrow allow cannot restrict
  what a broader allow already permits, and an explicit block beats every allow,
  so you cannot express "port 8000, but only from X" by adding a block. The
  restriction works only because the default inbound action is *block*: with no
  matching allow rule the port is closed, and this rule opens it for exactly one
  address.
- **Docker Desktop ships inbound allow rules for `com.docker.backend.exe` with
  `LocalPort Any` and `RemoteAddress Any`**, which would expose every published
  port to the whole network. On a default install they are scoped to the
  **Public** profile only. Check which profile the active network uses:

  ```powershell
  Get-NetConnectionProfile | Select-Object InterfaceAlias,NetworkCategory
  Get-NetFirewallRule -DisplayName 'Docker Desktop Backend' | Select-Object Profile,Action
  ```

  If the active network is Private and those rules are Public-only, the rule
  above behaves as intended. If the network is ever reclassified as Public — a
  single click in the network settings — those Docker rules take effect and
  port 8000 is open to everything on that network regardless of this rule.

```bash
docker compose up -d api
```

`TRUSTED_PROXY_IP` is not optional. uvicorn only honours `X-Forwarded-For` from
an address it trusts, so with it unset the limiter keys every visitor on the
front machine's address and the whole internet shares one bucket.

**On the front machine.** One line in its installed nginx config — the upstream:

```nginx
upstream safety_api {
    server <this machine's LAN address>:8000;    # was 127.0.0.1:8000
    keepalive 16;
}
```

```bash
sudo nginx -t && sudo systemctl reload nginx
```

Nothing else in that file changes: it is still the first hop from the internet,
so its own `$binary_remote_addr` rate limits and its TLS keep working as they
are. Do **not** add `set_real_ip_from` there — it is the edge, not behind one.

Verify from outside the LAN (a phone on cellular, not a browser on this
network — hairpin NAT often fails even when the path works):

```bash
curl -s https://<public-host>/api/v1/health
```

### 5d. A path prefix on a shared host

For when nginx on this machine already serves another application at the root of
`:80` and `:443`, and the certificate installed there covers one hostname with
no spare. Rather than a second hostname or a second port, the app takes a path:
`https://host/safety/`. The existing vhost keeps the listener, the hostname and
the certificate; nothing here issues or renews anything.

Paste both `location` blocks from `deploy/nginx/safety-subpath.conf` into the
`server {}` block that already owns `:443` — it is a snippet, not a vhost — then:

```bash
sudo nginx -t && sudo systemctl reload nginx
```

Set `TRUSTED_PROXY_IP` in `.env`. It is **not** `127.0.0.1`: Docker publishes
the API's port and rewrites the source address, so uvicorn sees the bridge
gateway. Read it off the container with
`docker compose exec api sh -c 'ip route | head -1'`.

Two things make the prefix work, and both are easy to break:

- **The trailing slash on `proxy_pass`** (`http://127.0.0.1:8000/`) strips
  `/safety/` before the request reaches the app, which is mounted at `/` and has
  no idea the prefix exists. Without the slash every request arrives as
  `/safety/api/v1/...` and 404s.
- **The front end derives the prefix from its own script URL** (`basePath` in
  `web/app.js` and `web/sw.js`). Assets in `index.html` are relative and follow
  the prefix by themselves, but API URLs are built from a string — a root-
  absolute one sends every fetch to `/api/v1/*` at the origin, where the outer
  site answers 404. The failure looks like a database problem and is not: the
  page renders, the shell is fine, the map is empty.

Verify from off the host, since that second failure is invisible locally:

```bash
curl -s  https://<host>/safety/api/v1/health
curl -so /dev/null -w '%{http_code} %{size_download}\n' \
  'https://<host>/safety/api/v1/cells?city=phl&resolution=8'
```

Health should report a non-zero `incidents`, and `cells` several hundred KB. A
404 on the second with a 200 on the first is the prefix mismatch above.

What this path does not give you: the `limit_req` tiers live in `http {}`, which
is a root-level edit to a file this app does not own, so nothing throttles a
~430 KB endpoint on an API with no authentication. Lift the zones out of
`deploy/nginx/safety.conf` before this is more than a demo. FastAPI's `/docs`
also breaks under a prefix — its HTML asks for `/openapi.json` at the origin
root — but `ENABLE_DOCS` is off in a public deployment and nothing the frontend
uses is affected.

## 6. Verify

```bash
sudo SMOKE_TIMEOUT=60 deploy/lib/smoke.sh 8000 -
```

Prints `smoke ok on :8000`. That checks `/api/v1/health` answers 200 (it reads
the database), `GET /` serves the UI, and `/api/v1/cities` answers 200. On
Windows run it from Git Bash or inside WSL — it is a bash script and needs
`curl` and `jq`.

Routing, if you started Valhalla:

```bash
curl -s http://127.0.0.1:8000/api/v1/directions/status | jq .modes
```

All four modes should report `available: true`. On the Windows tile path (4)
this is the check that replaces `fetch.sh`'s smoke test.

For the full walk-through of every endpoint with expected responses and sizes,
see the end-to-end section of `CLAUDE.md`.

## 7. Keeping it running

Nothing above is scheduled. `safety.ops` works out what each city is missing and
runs only that, so one entry covers refresh.

**Linux — cron:**

```
23 */6 * * * cd /srv/safety && /usr/bin/docker compose run --rm api python -m safety.ops >> /var/log/safety-ops.log 2>&1
17 4  * * 0 /srv/safety/deploy/valhalla/fetch.sh >> /var/log/valhalla-fetch.log 2>&1
49 3  * * * cd /srv/safety && /usr/bin/docker compose --profile public run --rm certbot renew --webroot -w /var/www/certbot && /usr/bin/docker compose --profile public exec proxy nginx -s reload
```

Six-hourly matches the ETL's own cadence; a city whose portal is down is retried
after `OPS_RETRY_COOLDOWN_HOURS` (6). Drop the third line if host nginx and
`certbot.timer` are handling renewal (5b).

**Windows — Task Scheduler.** Same three jobs. With Docker Desktop, run them as
your own account with *Run whether user is logged on or not*; inside WSL, wrap
them in `wsl -d Ubuntu -u root --` as in 1b step 5.

```powershell
# the six-hourly data refresh (Docker Desktop form)
$a = New-ScheduledTaskAction -Execute "C:\Program Files\Docker\Docker\resources\bin\docker.exe" `
       -Argument "compose run --rm api python -m safety.ops" -WorkingDirectory "C:\srv\safety"
$t = New-ScheduledTaskTrigger -Once -At 00:23 -RepetitionInterval (New-TimeSpan -Hours 6)
Register-ScheduledTask -TaskName "safety ops" -Action $a -Trigger $t -RunLevel Highest
```

For the weekly tile refresh, call `bash.exe` with `deploy/railway/fetch-tiles.sh`
and the directory `VALHALLA_DATA_DIR` names, then
`docker compose --profile routing restart valhalla`. Task Scheduler does not
capture output the way cron does — add `*>> C:\srv\safety\logs\ops.log` to the
command, or check the task's Last Run Result.

**Backups are not covered here and are a real gap.** The nightly `pg_dump` that
used to run on the old host went with the systemd units that were pruned, and
nothing replaced it. `docker compose exec db pg_dump` on a schedule of your
own is the minimum.

## 8. What is verified, and what is not

- **Executed on 2026-11-24, on Docker Desktop for Windows with a Linux
  engine:** fresh clone, `docker compose build api`, 24 migrations against an
  empty PostGIS, `python -m safety.bootstrap` loading 38,076 live Philadelphia
  incidents, all three containers healthy, `deploy/lib/smoke.sh`, every HTTP
  endpoint, all four direction modes on real tiles, 471 Python and 75 JS tests.
- **Executed in a clean `ubuntu:24.04` container:** the `apt` sequence in 1a.
- **Never executed anywhere:** nginx and TLS. Section 5 is transcribed from the
  configs' own install headers and the live host's working file.
- **Never executed:** the whole of 1b. Windows Server, WSL 2 as a host for this
  stack, the startup tasks and the port proxy are written from Microsoft's and
  Docker's documentation. The Windows *facts* in it — Docker Desktop being
  unsupported on Server, `wsl --install` on Server 2022/2025, `[boot]
  systemd=true`, `instanceIdleTimeout`, the firewall behaviour in 5c — are from
  those vendors' current docs and from this project's own measurements, but the
  sequence has not been run end to end.
- **One city, one month** in the measured run, not the full six-city,
  twelve-month load. The pipeline is proven; the hours and disk figures for all
  six are extrapolations.
- A simpler alternative to all of this, if the machine is the problem rather
  than the plan: `railway.md` deploys the same stack to Railway in one command.

## Troubleshooting

| Symptom | Cause |
|---|---|
| `POSTGRES_PASSWORD is not set` | `.env` missing or unset. It has no default on purpose. |
| `password authentication failed` after editing `POSTGRES_PASSWORD` | The image only honours it at `initdb`, on an empty data directory. On an existing volume the role keeps its old password: change it with `docker compose exec db psql -U "$POSTGRES_USER" -d postgres -c "ALTER USER ... PASSWORD ..."`, or delete the volume and reload. |
| `exec /usr/local/bin/docker-entrypoint.sh: no such file or directory` | CRLF line endings on a shell script. See the Windows traps in section 1. |
| API healthy, map empty | `bootstrap` has not finished. Check `/api/v1/progress`. |
| drive/walk/bike "unavailable" | Valhalla is down or has no tiles. `/api/v1/directions/status` says which. |
| `bind source path does not exist` on valhalla | Run the tile install in section 4 first; the mount is deliberately not auto-created. On Windows check `VALHALLA_DATA_DIR` is a path Docker Desktop has file sharing for. |
| 429s under light use | nginx rate limits are per client address. Behind another proxy, every client shares one bucket — see the `real_ip` notes in section 5. |
| Routes rejected as "outside" | Both endpoints must be inside one covered city's bbox. |
| Windows: images will not run, `no matching manifest` | Docker Desktop is in Windows-container mode. Switch to Linux containers. |
| Windows: site answers on the host but not from another machine | WSL's NAT does not forward external traffic. Section 1b step 6. |
| Windows: everything stops after a reboot | Docker Desktop starts at sign-in, not at boot; a WSL distro does not start at all on its own. Section 1b step 5. |
| Windows: `docker` works in PowerShell but not in WSL | Two different engines. With Docker Desktop, enable WSL integration for the distro; with 1b, the engine lives in the distro and PowerShell has no client. |
