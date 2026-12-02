# Deploying on a bare Linux server

Three containers: `db` (PostGIS), `api` (FastAPI + the static frontend), `valhalla`
(street routing). nginx runs on the host and terminates TLS.

Every command below was executed end to end on 2026-11-24 against a fresh clone
and a fresh database. Figures marked *(measured)* came from that run.

## 1. Requirements

Ubuntu 24.04 LTS (or any distro with Docker Engine 25+). Needs `sudo`.

| | |
|---|---|
| CPU / RAM | 2 vCPU, 4 GB minimum. Valhalla is capped at 1.5 GB and the database asks for 256 MB of shared buffers. |
| Disk | 25 GB. Image 322 MB *(measured)*; routing tiles 1.1 GB download, ~1.2 GB installed *(measured)*; per city roughly 230 MB of raw snapshots and 160 MB of database for a rolling year — Philadelphia at 38,076 incidents was 234 MB and 157 MB *(measured)*. Chicago and Los Angeles are several times that. |
| Network | Outbound HTTPS. The server pulls from six city open-data portals, `api.transitous.org`, `photon.komoot.io`, and GitHub for the tiles. |
| Ports | 80 and 443 inbound. Nothing else: the database, API and Valhalla publish on loopback only. |

Host packages — this exact sequence was run on a clean `ubuntu:24.04` *(measured)*:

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
image — no Python, no compiler, no PostgreSQL on the host.

## 2. Clone and configure

```bash
sudo mkdir -p /srv && cd /srv
sudo git clone https://github.com/ryanfio15/Crime-Prevention-and-Personal-Safety-Application.git safety
cd safety
sudo cp .env.example .env
sudo chmod 600 .env
```

Edit `.env`. One value is mandatory — the stack refuses to start without it:

```
POSTGRES_PASSWORD=<a long random string>
```

Generate one with `openssl rand -hex 32`, matching `.env.example`. Worth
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
of it waiting on the city portals. Run it under `screen`/`tmux`, or expect to
leave the SSH session open. Exit status is non-zero if any city was left
unfinished; just run it again.

```bash
sudo docker compose up -d api
```

## 4. Install the routing tiles and start Valhalla

The tiles are not built on this server — a build needs ~4 GB RAM and ~6.5 GB
disk. GitHub Actions (`.github/workflows/valhalla-tiles.yml`) builds them monthly
and publishes a release tagged `valhalla-tiles-YYYYMMDD`.

```bash
sudo deploy/valhalla/fetch.sh
```

That picks the newest release, downloads the three assets, verifies them against
`SHA256SUMS`, smoke-tests every city by car, foot and bike in a throwaway
container on port 58003, and only then swaps `/srv/valhalla/current` and
restarts the live service. A build that fails either smoke test is rejected and
nothing live changes.

Then start it:

```bash
sudo docker compose --profile routing up -d valhalla
```

Valhalla is behind a profile deliberately: a plain `docker compose up -d` never
starts it, and nothing about a deploy depends on routing. With it down, the map
and transit directions carry on and drive/walk/bike report themselves
unavailable.

To keep tiles current, run `deploy/valhalla/fetch.sh` weekly from cron:

```
17 4 * * 0 /srv/safety/deploy/valhalla/fetch.sh >> /var/log/valhalla-fetch.log 2>&1
```

## 5. nginx and TLS

Four ways to do this; pick one.

- **5a — the `proxy` container.** nginx and certbot from this compose file.
  Works on any Docker host including Windows. Use it unless one of the others
  describes your situation; it is the only self-contained option.
- **5b — host nginx.** The original path for a Linux server running the app
  itself. Needs certbot's nginx plugin and systemd, so not Windows.
- **5c — another machine on the LAN fronts this one.** For when the public
  hostname's port forward already points at a different machine that holds a
  working certificate, and the app has moved here. That machine keeps TLS; this
  one serves plain HTTP over the LAN and runs no nginx.
- **5d — a path prefix on a shared host.** For when this machine's nginx
  already serves someone else's application at the root of `:80`/`:443` and
  there is no second hostname to be had. The app goes to a path instead:
  `https://host/safety/`. This is what is deployed.

5a and 5c are mutually exclusive in practice: whichever machine holds the
router's `:80`/`:443` forward is the edge, and there is only one forward.

### 5a. The `proxy` container (any Docker host)

Set `PUBLIC_HOST` and `ACME_EMAIL` in `.env`. The hostname must already resolve
to this network's public IP, with `:80` and `:443` forwarded to **this** machine.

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

Certificates last 90 days and **nothing here schedules that** — on Linux a cron
or systemd timer, on Windows a Task Scheduler entry. It is the one part of this
deploy that is not in the repository.

`proxy` is the only service published beyond loopback. `db`, `api` and
`valhalla` stay on `127.0.0.1`; do not change them to `0.0.0.0`.

Two settings have to agree, or the rate limits key on the proxy instead of the
visitor and everyone shares one bucket: the proxy's fixed address on the `edge`
network (`172.28.0.2`) and `api`'s `FORWARDED_ALLOW_IPS`. Change them together.

If something else on the LAN fronts this proxy — for instance another machine
keeps the router's port forward and reverse-proxies here — then uncomment the
`set_real_ip_from` block in `deploy/nginx/safety-proxy.conf.template` and name
that machine, for the same reason.

### 5b. Host nginx (Linux server)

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

Then restrict the port to the front machine and apply:

```powershell
# PowerShell as Administrator. Without this, every device on the LAN can reach
# an unauthenticated API.
New-NetFirewallRule -DisplayName "safety api from proxy" -Direction Inbound `
  -Protocol TCP -LocalPort 8000 -RemoteAddress <front machine's LAN address> `
  -Action Allow
```

Two things about Windows Firewall that decide whether that rule does anything:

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

Set `TRUSTED_PROXY_IP` in `.env` as for 5b. It is **not** `127.0.0.1`: Docker
publishes the API's port and rewrites the source address, so uvicorn sees the
bridge gateway. Read it off the container with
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
the database), `GET /` serves the UI, and `/api/v1/cities` answers 200.

For the full check, see the end-to-end section of `CLAUDE.md`, which walks every
endpoint with expected responses.

## 7. Keeping data fresh

Nothing above is scheduled. `safety.ops` works out what each city is missing and
runs only that, so one cron entry covers refresh:

```
23 */6 * * * cd /srv/safety && /usr/bin/docker compose run --rm api python -m safety.ops >> /var/log/safety-ops.log 2>&1
```

Six-hourly matches the ETL's own cadence; a city whose portal is down is retried
after `OPS_RETRY_COOLDOWN_HOURS` (6).

## Troubleshooting

| Symptom | Cause |
|---|---|
| `POSTGRES_PASSWORD is not set` | `.env` missing or unset. It has no default on purpose. |
| `password authentication failed` after editing `POSTGRES_PASSWORD` | The image only honours it at `initdb`, on an empty data directory. On an existing volume the role keeps its old password: change it with `docker compose exec db psql -U "$POSTGRES_USER" -d postgres -c "ALTER USER ... PASSWORD ..."`, or delete the volume and reload. |
| API healthy, map empty | `bootstrap` has not finished. Check `/api/v1/progress`. |
| drive/walk/bike "unavailable" | Valhalla is down or has no tiles. `/api/v1/directions/status` says which. |
| `bind source path does not exist` on valhalla | Run `deploy/valhalla/fetch.sh` first; the mount is deliberately not auto-created. |
| 429s under light use | nginx rate limits are per client address. Behind another proxy, every client shares one bucket — see the `real_ip` note in `CLAUDE.md`. |
| Routes rejected as "outside" | Both endpoints must be inside one covered city's bbox. |
