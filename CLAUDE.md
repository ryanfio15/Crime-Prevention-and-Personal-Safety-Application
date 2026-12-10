# CLAUDE.md

## Rules

**Rule 0 — read the Git section first.** Every agent working on this repository
reads [section 6, "Git"](#6-git) before doing anything else. It is the running
record of what each commit changed and why, and it is the only place the
pruning decisions are written down — without it you will not know why a file
you expect to exist does not.

**Rule 0b — keep it current.** Whenever you commit or push, append the details
to the Git section in the same change: the commit subject, what moved, why, and
anything a later reader would otherwise have to rediscover. A commit that does
not update the Git section is incomplete. Newest entry at the top.

The rules below are the ones this document was originally built under, and the
order the work was done in.

1. **Clone the repository into a clean Linux environment.** Not the working tree —
   a fresh `git clone` from GitHub, so nothing uncommitted or locally cached can
   make the deploy look like it works.
2. **Download every resource, package and requirement needed to compose the
   containers.** Nothing hand-placed, nothing assumed already present.
3. **Document each required component, and how to install it, in `DEPLOY.md`.**
   `DEPLOY.md` was for a bare Linux server and stayed short. **It now covers
   Windows too** — Windows Server 2022/2025 via WSL 2 with the engine inside the
   distro, and Windows 10/11 Pro via Docker Desktop — because the Linux-only
   scope was a property of the original brief, not of the stack. The sections
   are platform-split so the shared middle is written once: section 1 is the
   runtime per platform (1a/1b/1c), sections 2–4 and 6 are identical
   everywhere, and only TLS (5) and scheduling (7) fork again. The TLS
   subsection letters `5a`–`5d` are load-bearing — this file cites them nine
   times — so section 5 keeps its number whatever else moves.
4. **Get the site running with all containers live** before documenting anything
   as working.
5. **Run the unit tests and record their context here** — which exist, which
   matter most, what the bulk of them cover.
6. **This file is the specification for pruning.** Anything in the repository not
   described here is to be removed. Nothing is archived; GitHub holds the
   history.

### What was actually executed, and what was not

Run on 2026-11-24. Every figure and status in this document came from that run.

- Fresh `git clone` of `origin/main` at `2d5c6d9` into a scratch directory,
  isolated under its own Compose project, ports, and volumes. The existing local
  dev stack was left untouched.
- `docker compose build api` → image built, 322 MB, no source compilation.
- 24 migrations applied to an empty PostGIS; 1,224 crosswalk rows, 2 severity
  schemes, 66 weights loaded.
- `python -m safety.bootstrap --cities phl` with a one-month backfill → 38,076
  Philadelphia incidents pulled live from `phl.carto.com`, census denominator and
  all gold rollups built. Exit 0.
- All three containers reported healthy at once; `deploy/lib/smoke.sh` passed.
- Every HTTP endpoint exercised (section 3), including live geocoding via Photon,
  live transit via Transitous, and drive/walk/bike via Valhalla on the real
  1.1 GB tile release.
- 471 Python tests and 75 JS tests passed.
- The `DEPLOY.md` apt sequence was executed in a clean `ubuntu:24.04` container.

**Deviations, stated plainly.** These are the limits of the verification, not
things the document hides:

- **Not a real VM.** The clean environment was a container and a fresh clone on a
  Windows host running Docker Desktop with a Linux engine, not a provisioned
  Linux server. Package installation and the clone-to-running sequence are
  genuinely tested; kernel, systemd, UFW/iptables and certbot behaviour on a real
  host are not.
- **nginx and TLS were not executed.** Section 5 of `DEPLOY.md` is transcribed
  from the config's own install header and the live host's working file. It is
  the one part of the deploy nobody has re-run end to end here.
- **One city, one month.** Not the full six-city, twelve-month load. The pipeline
  is proven; the hours and the disk figures for all six are extrapolations and
  are marked as such.
- **Harness-only changes** in the scratch clone: `container_name` lines dropped
  and published ports moved, because the live dev stack already held
  `safety_db`, 55432 and 8000. Neither change belongs in the deliverable.

### One change this required

`docker-compose.yml` defined only `db` and `valhalla`. There was no `api`
service — the API ran either from the systemd release tree or from a hand-started
container. "Clone, compose, site is live" therefore did not exist. An `api`
service was written and verified: builds from the local `Dockerfile`, overrides
`POSTGRES_HOST=db` and `VALHALLA_URL=http://valhalla:8002` for in-network
addressing, mounts a named volume at `/data/bronze`, publishes
`127.0.0.1:8000`, waits on the database's healthcheck, joins both the default
and `routing` networks, and has its own healthcheck against `/api/v1/health`.
This is an addition, not a prune.

---

## 1. What the service is

A crime-density map of six US cities with safety-aware directions. One rolling
year of incident data per city, aggregated into H3 hexagons at three resolutions,
scored against a published severity scale and a census population denominator,
served as GeoJSON to a MapLibre frontend. Directions come in four modes, each
annotated with the activity level of the cells the route passes through.

Cities: `phl` Philadelphia, `chi` Chicago, `sea` Seattle, `lax` Los Angeles,
`dc` Washington DC, `aus` Austin.

Five services, three of them profile-gated:

| Service | Image | Role |
|---|---|---|
| `db` | `postgis/postgis:17-3.5` | Everything persistent. Published on `127.0.0.1:55432`. |
| `api` | built from `./Dockerfile` | FastAPI + the static frontend, one process. Published on `127.0.0.1:8000`. Also runs the ETL with a different command. |
| `valhalla` | `ghcr.io/valhalla/valhalla:3.9.1` (digest-pinned) | Street routing. Published on `127.0.0.1:58002`, behind the `routing` profile. |
| `proxy` | `nginx:1.27-alpine` | TLS and the rate limits. **The only service published on `0.0.0.0`** — `80` and `443`. Behind the `public` profile. |
| `certbot` | `certbot/certbot:v3.1.0` | Certificate issuance and renewal. `run --rm` only, never a running service. Behind the `public` profile. |

Only `db` and `api` start by default. Everything else is profile-gated, so a
plain `docker compose up -d` binds nothing beyond loopback and the machine stays
invisible from the network.

TLS is terminated either by the `proxy` container (`DEPLOY.md` 5a, and the only
self-contained option on Windows — `certbot --nginx` and systemd do not exist
there) or by host nginx on a Linux server (`DEPLOY.md` 5b). Either way nothing
but the proxy is reachable from outside.

On Windows the images still run on Linux, in the WSL 2 kernel: Docker Desktop
provides it on Windows 10/11 Pro, and on Windows Server — where **Docker
Desktop is not supported at all** — the engine is installed inside the WSL
distribution instead (`DEPLOY.md` 1b). The one thing with no Linux equivalent
is getting traffic *into* that VM: WSL's default NAT forwards `localhost` to
the host but nothing from the network, so a public deployment needs either
`networkingMode=mirrored` or a `netsh interface portproxy` re-applied at every
boot, because the VM's address changes.

## 2. Necessary components

### 2.1 Application package — `safety/` (52 files, all required)

**Entry points.** `safety/api/main.py` is the ASGI app: nine endpoints, the
response cache, the connection pool, and it mounts `web/` at `/`.
`safety/migrate.py` applies `db/migrations/` under an advisory lock with
checksums. `safety/etl/run.py` is the ETL CLI (`backfill`, `incremental`,
`enable`, `gold`, `log`, `weights`). `safety/ops.py` is the convergence planner —
it works out what a city is missing and runs only that, which is why one cron
entry suffices. `safety/bootstrap.py` chains migrate → enable → converge, and is
the documented first load.

**Support.** `config.py` (every setting, read from `.env` via pydantic-settings),
`db.py` (connections, partitions, `wait_for_db`), `h3grid.py` (cell geometry and
lookup), `joblock.py` (the cluster-wide ETL advisory lock), `ranking_sql.py`,
`schemawait.py`, `shards.py`.

**`safety/api/`.** `repository.py` all SQL for the serving layer;
`ratelimit.py` the in-process per-client limiter; `security.py` the security
headers; `directions.py` the four routing endpoints and their request
validation.

**`safety/etl/`.** Six adapters (`austin`, `chicago`, `los_angeles`,
`philadelphia`, `seattle`, `washington_dc`) over a shared `socrata.py` and
`base.py`; `bronze.py` raw snapshots, `transform.py` → silver,
`gold.py` the rollups, `census.py` the TIGER population denominator,
`boundary.py`, `location.py`, `windows.py`, `retention.py` (the rolling year),
`withdrawn.py` (records retracted upstream), `validate.py`, `pending.py`,
`progress.py`.

**`safety/routing/`.** `service.py` orchestration, `providers.py` the three
provider clients, `scoring.py` route activity scoring, `detours.py` safer-route
search, `breaker.py` circuit breaker, `budget.py` + `ttlcache.py` the daily
allowances and caching, `cities.py` point-in-city, `polyline.py`, `schema.py`,
`errors.py`.

### 2.2 Schema — `db/migrations/` (24 files, all required)

`001`–`024`, applied in order. **Immutable**: each is checksummed on apply and
`safety/migrate.py` fails if a file's content changes after the fact. They are
not to be renumbered, squashed, edited or deleted, ever. Schemas:
`reference` (registry, crosswalks, severity), `etl` (ledger, pulls, withdrawn),
`silver` (normalised incidents, partitioned by year), `gold` (the rollups the
API reads), `public` (`schema_migration`, `provider_budget`).

### 2.3 Reference data — `reference/` (8 files, all required)

Six crosswalk CSVs mapping each city's local offence codes to the common
taxonomy, plus `severity/schemes.csv` and `severity/weights_nscs_v1.csv`.
Loaded by `safety/migrate.py` on every run — 1,224 crosswalk rows, 2 schemes,
66 weights *(measured)*. Without these the ranking has no severity scale.

### 2.4 Frontend — `web/` (16 files, all required)

`index.html`, `app.js` (the map, 159 KB served), `directions.js`, `styles.css`,
`theme.js`, `hours.js`, `html.js`, `progress.js`, `sw.js` + `sw-register.js`
(service worker), and five Nunito `.woff2` weights under `fonts/` with their
OFL licence. Served by the API itself, not a separate container. All eleven
assets verified 200 *(measured)*.

**`web/vendor/` — vendored third-party libraries (3 files, all required).**
`maplibre-gl.js` (954,516 B), `maplibre-gl.css` (69,430 B), `h3-js.umd.js`
(188,853 B) — maplibre-gl 5.9.0 and h3-js 4.2.1, the exact published builds.
These used to load from `unpkg.com` with subresource integrity, which protected
the bytes but not availability: an unpkg outage, or a client with no route to
it, left the page with no map. They are served from this origin now, they are in
the service worker's cached shell, and the CSP allows no third-party script or
style origin at all. `ci.yml` re-checks their SHA-384 hashes on every run and
fails if `index.html` mentions unpkg again.

The one remaining third-party origin is `basemaps.cartocdn.com`, which serves
the basemap raster tiles. That is imagery, not code; it cannot be vendored, and
the CSP still allows it under `img-src` and `connect-src`. With it unreachable
the hexagons and all data still draw — only the map backdrop is missing.

Hashes, for bumping a version (`openssl dgst -sha384 -binary <f> | openssl base64 -A`):

```
maplibre-gl.css  sha384-gNYNsUmuZqDYiT3gbirWTV5K7rt71RoveS/yXAaU09d4ZUmeDVTD3XoqB6uJAIFR
maplibre-gl.js   sha384-81ppUWZZO+pveTPk4qU9cZuScEFULHfuOMHVJHFZ7xVBlWQTG1zsPrVIMGAl1WMb
h3-js.umd.js     sha384-ViAXEmpUtfR6LTFA4VPFElyF4q6ysOu7yi4fs2v5udUWy6l162CdHpDx1SyS870v
```

### 2.5 Container and deploy files

Required: `Dockerfile`, `docker-entrypoint.sh` (chowns `BRONZE_ROOT`, then drops
root via `setpriv`), `docker-compose.yml`, `.dockerignore`, `.env.example`,
`requirements.txt`, `requirements-dev.txt`, `pytest.ini`, `LICENSE`, and
`.railwayignore` (what `railway up` leaves out of its upload — the Railway
deploy below; it was pruned and is back).

Surviving from `deploy/`:

- `deploy/nginx/safety.conf` — the production front end for **host** nginx on
  Linux: rate-limit zones, gzip, proxy headers, the two-tier limiter. Kept for
  that path; `DEPLOY.md` 5b.
- `deploy/nginx/safety-proxy.conf.template` — the same front end as a
  **container**, for the `public` compose profile and `DEPLOY.md` 5a. Four
  differences from the above and no others: the upstream is `api:8000` (inside a
  container `127.0.0.1` is the container itself), the TLS and :80-redirect
  blocks are written out instead of injected by `certbot --nginx`, the hostname
  is `${PUBLIC_HOST}` substituted by the nginx image's envsubst at start, and
  there is an ACME webroot location so renewal does not need downtime. This is
  the path that works on Windows, where certbot's nginx plugin and systemd do
  not exist.
  (`deploy/nginx/safety-dev.conf` was removed in the prune — see section 5.)
- `deploy/nginx/safety-subpath.conf` — **the config the live deployment
  actually uses.** Two `location` blocks to paste into a vhost that someone else
  already owns, serving the app at `https://host/safety/`; `DEPLOY.md` 5d. Not a
  `server` block, so it terminates nothing. The trailing slash on `proxy_pass`
  is what strips the prefix, and the front end's `basePath` is what puts it back
  on the API URLs — both halves are required and each fails silently alone.
- `deploy/valhalla/fetch.sh`, `smoke.sh`, `build.sh`, `regions.tsv` — tile
  install, tile smoke test, the Actions-side build, and the city list. `build.sh`
  runs in CI, not on the server, but the workflow needs it.
- `deploy/lib/smoke.sh` — the end-to-end HTTP check. Section 3 and `DEPLOY.md`
  both depend on it.

**`deploy/railway/` — the second deployment target (7 files, all required).**
Restored after the prune, which had removed the whole directory with the rest
of the platform-specific paths; `railway.md` is its guide and the only document
that describes it. Everything here is additive — no file outside the directory
depends on it, and the compose deploy is unaffected.

- `up.sh` — the whole deployment in one command: it creates the Railway
  project, the four services, both volumes and the public domain, sets every
  variable and every service setting, uploads and builds, and prints the URL.
  Idempotent: rerun it to update in place. **Cities are arguments** —
  `up.sh phl chi sea`, or `--all` — because one rolling year of all six is
  about 7 GB of database and hours of loading, more than a Railway service
  comfortably holds; with none named it loads `phl` alone. It also sets
  `SHARD_CITIES` to the chosen list, which is what makes a *subset* hold:
  migration 006 seeds the registry with `phl` enabled, so without it a
  Chicago-only deploy would quietly load Philadelphia too (`safety/bootstrap.py`
  is the only reader of that variable, and it switches off every enabled city
  the list does not name). Deploy settings that the CLI has no command for go
  through Railway's GraphQL API via `railway api`, so `railway login` is the
  only credential.
- `db.Dockerfile` + `db-init.sh` — the same PostGIS image compose runs, with
  `PGDATA=/db/pgdata` — **not** the image's `/var/lib/postgresql/data`, because
  Railway refuses a volume mount path under `/var` outright, and a
  *subdirectory* of the mount because a fresh Railway volume holds `lost+found`
  and `initdb` refuses a non-empty directory — and a first-start script that creates
  `safety_app`, the non-superuser owner the app connects as. This is the one
  thing the Railway deploy does better than the compose one, where the API is a
  superuser.
- `start-api.sh` — the `api` start command: wait for the database (up to 20
  minutes, for a first `initdb`), `python -m safety.migrate`, then uvicorn on
  `$PORT`.
- `etl_tick.py` — the `etl` worker: a tick at start, then hourly at :20 UTC,
  each step a subprocess, all of it under the ETL advisory lock. It is the
  compose deploy's `bootstrap` plus its cron entry in one always-on service,
  because a Railway volume attaches to one service only and the bronze archive
  has to belong to whatever runs the pulls.
- `valhalla.Dockerfile` + `fetch-tiles.sh` — routing with the ~1.1 GB tile
  release baked into the image at build time (Railway has no init container and
  no host directory to mount). `fetch-tiles.sh` is new: it replaces
  `scripts/fetch_valhalla_tiles.py`, which the prune removed, and is not
  `deploy/valhalla/fetch.sh` — that script's symlink swap, candidate container,
  restart and rollback are all meaningless inside a build stage. It resolves
  the newest `valhalla-tiles-*` release through the API rather than GitHub's
  `/releases/latest`, because the tiles workflow publishes with
  `--latest=false` on purpose.

Surviving from `.github/workflows/`:

- `ci.yml` — the test gate. Its `shellcheck` and `bash -n` steps enumerate the
  surviving scripts by path; a glob that matches nothing fails the step, so the
  list has to be trimmed with any prune and extended with any new script
  (`deploy/railway/*.sh` is back in it, and `etl_tick.py` is in the
  byte-compile).
- `valhalla-tiles.yml` — builds and publishes the monthly tile release.
  `DEPLOY.md` section 4 has no source of tiles without it.

### 2.6 Configuration

`safety/config.py` is the single source of truth and `.env.example` documents
every key. `POSTGRES_PASSWORD` is the only value with no default — by design, so
a well-known password cannot reach a deployment. Settings that matter most:
`BACKFILL_MONTHS`, `RETENTION_DAYS`, `ENABLE_RATE_LIMIT`, `DIRECTIONS_ENABLED`,
`SOCRATA_APP_TOKEN`, `ROUTING_CONTACT`, `TRANSIT_DAILY_BUDGET`,
`GEOCODE_DAILY_BUDGET`, `BOOTSTRAP_CITIES`.

**Four keys are read by `docker-compose.yml` only, never by `config.py`** — the
app has no idea they exist, so do not look for them in `Settings`:

| Key | Default | Purpose |
|---|---|---|
| `PUBLIC_HOST` | *(empty)* | A **bare hostname** — no scheme, port or path — for the proxy's `server_name` and its certificate. `DEPLOY.md` 5a. Needed only by the `public` profile, but **do not make it a required variable**: Compose interpolates the whole file before it reads profiles, so `${PUBLIC_HOST:?…}` fails `up -d api`, `logs` and `ps` on a deployment that never starts `proxy`. Unset, nginx refuses to start on an empty `server_name`, which is the same error where it belongs. |
| `ACME_EMAIL` | *(none)* | Let's Encrypt expiry notices, first issuance only. |
| `API_BIND` | `127.0.0.1` | Where the API's published port binds. `0.0.0.0` only for `DEPLOY.md` 5c, where a proxy on another machine must reach it across the LAN. The API has no authentication, so that needs a host firewall rule naming the proxy. |
| `TRUSTED_PROXY_IP` | `172.28.0.2` | The single address uvicorn honours `X-Forwarded-For` from, i.e. the reverse proxy. The default is the `proxy` container on the `edge` network. Wrong value and `safety/api/ratelimit.py` keys every visitor into one bucket; a CIDR or `*` lets a client forge the header and mint a bucket per spoofed address. |

`API_BIND` and `TRUSTED_PROXY_IP` go together, and so do `TRUSTED_PROXY_IP` and
the proxy's actual address — three pairs of values that have to agree across two
machines in the 5c topology, which is the main reason to prefer 5a when there is
a choice.

## 3. End-to-end verification over HTTP

Against the running stack. Replace `127.0.0.1:8000` with the public origin to
check through nginx and TLS. Every status and size below was observed on the
verification run *(measured)*.

### 3.1 The one-command check

```bash
SMOKE_TIMEOUT=60 deploy/lib/smoke.sh 8000 -
```

→ `smoke ok on :8000`. Health answers 200, `GET /` serves the UI,
`/api/v1/cities` answers 200. The third argument is the expected commit; `-`
skips that check.

### 3.2 Read endpoints

```bash
B=http://127.0.0.1:8000
curl -s $B/api/v1/health
curl -s $B/api/v1/cities
curl -s $B/api/v1/quality
curl -s $B/api/v1/progress
curl -s $B/api/v1/methodology
curl -s $B/api/v1/version
```

| Endpoint | Expect | Observed |
|---|---|---|
| `/api/v1/health` | 200, `status: ok`, non-zero `incidents`. Reads the database — a 503 here means the pool or schema is wrong. | 221 B, 38,076 incidents |
| `/api/v1/cities` | 200, one object per enabled city with bbox, centre, coverage dates, `cell_count_r8/r9`. Drives the city picker. | 1,927 B |
| `/api/v1/quality` | 200, per-city provenance and freshness. | 1,524 B |
| `/api/v1/progress` | 200, backfill progress. The right place to look while `bootstrap` runs. | 175 B |
| `/api/v1/methodology` | 200, the scoring explanation the UI links to. | 12,081 B |
| `/api/v1/version` | 200, pipeline version. Polled once a minute per open tab. | 123 B |

### 3.3 The map layer — the expensive one

```bash
curl -s -o /dev/null -w '%{http_code} %{size_download} %{time_total}\n' \
  "$B/api/v1/cells?city=phl&resolution=8"
curl -s "$B/api/v1/cells?city=phl&resolution=8" | jq '.features[0].properties'
```

200, 429,261 B in 0.06 s for Philadelphia at resolution 8 *(measured)*. A
GeoJSON `FeatureCollection`; each feature is a hexagon with `h3`, `rank`,
`tier`, `count`, `per_km2`. Resolutions 8, 9 and 10 are valid — 10 is the
largest and slowest. Cached gzip-compressed and served without
recompression.

Also: `/api/v1/cells/{h3_index}` for one cell, and `/api/v1/cities/{source_id}`.

### 3.4 Frontend

```bash
for p in / /app.js /styles.css /directions.js /sw.js /fonts/nunito-latin-700-normal.woff2; do
  curl -s -o /dev/null -w "$p %{http_code}\n" "$B$p"
done
curl -s -o /dev/null -w '%{http_code}\n' $B/docs     # Swagger, if ENABLE_DOCS
```

All 200. `GET /` was 27,175 B. In a browser the map should draw hexagons, the
city picker list six cities, and the Directions button be present (it hides
itself when `DIRECTIONS_ENABLED` is off).

### 3.5 Directions and geocoding

```bash
curl -s $B/api/v1/directions/status | jq .modes

curl -s -X POST $B/api/v1/geocode -H 'Content-Type: application/json' \
  -d '{"q":"City Hall, Philadelphia","city":"phl"}'

curl -s -X POST $B/api/v1/directions -H 'Content-Type: application/json' \
  -d '{"from":{"lat":39.9480,"lng":-75.1800},"to":{"lat":39.9650,"lng":-75.1600},"mode":"walk"}'
```

`/directions/status` must show all four modes `available: true`. Observed with
all three containers up *(measured)*:

| Mode | Provider | Result |
|---|---|---|
| `drive` | Valhalla | 200, 3 routes, 325 s / 4,594 m, 16 steps, 0.40 s |
| `walk` | Valhalla | 200, 3 routes, 2,416 s / 3,390 m, 26 steps, 0.07 s |
| `bike` | Valhalla | 200, 3 routes, 787 s / 3,588 m, 8 steps, 0.04 s |
| `transit` | Transitous | 200, 5 routes, 1,560 s / 3,957 m, 1 transfer, 0.93 s |

Geocoding returned real Photon results for City Hall. Every route carries an
`activity` block — that is the safety annotation, and its absence means the
gold layer is not loaded.

**Request shape matters** and is easy to get wrong by hand: the body uses
`from`/`to` (not `origin`/`destination`), geocode takes `q` (not `query`), and
both models are `extra="forbid"` — an unexpected key is a 422, not an ignored
field.

### 3.6 Correct failures

These are part of a healthy system, not faults:

| Request | Expect |
|---|---|
| Either endpoint outside a covered city bbox | 422 `{"code":"outside"}` |
| Any Valhalla mode with `valhalla` down | 503 `{"code":"provider_unavailable"}`; transit and the map unaffected |
| `/api/v1/cells` faster than 2 r/s through nginx | 429 after burst 10 |
| Extra or misnamed body field | 422 |
| Pool saturated or query past `API_STATEMENT_TIMEOUT_MS` | 503 with `Retry-After` |

Confirmed on the run: both the `outside` 422 and the `provider_unavailable` 503
behaved exactly as above.

## 4. Unit tests

**Keep the whole suite.** 31 Python test files, 472 tests collected (414 without
a database, 58 marked `db`), plus 7 JS files with 81 tests. All green
*(measured)*. They cost nothing at runtime and are the only safety net for the
pruning.

### 4.1 Running them

```bash
python -m pytest -q -m "not db"                      # 414, no database
SAFETY_TEST_DB=1 python -m pytest -q -m db           # 58, needs live PostGIS
node --test tests/js/*.test.mjs                      # 81, needs Node 22+
```

> **The `db` tests destroy data. Never point them at a loaded database.**
> They are not read-only and they do not sandbox themselves: they write to the
> real schema in whatever database `POSTGRES_*` names. `tests/test_retention.py`
> runs the actual prune against `silver.incident`, and the
> `test_gold_invariants.py` fixture builds its synthetic city under
> **`source_id = 'phl'`** — so it overwrites Philadelphia's real silver rows and
> its `gold.city_snapshot` row.
>
> This was learned the expensive way on 2026-11-30: one run of
> `-m db` against the populated dev database took it from 924,950 incidents to
> 347,176 — `chi` silver emptied outright (225,702 → 0) and `phl` reduced to the
> fixture's 400 rows. Recovery was a 12-month re-backfill of both cities from the
> city portals, because `BRONZE_ROOT` held no snapshots to reprocess from.
> Chicago is the nastier failure: its `city_snapshot` row survives and keeps
> advertising its old `incident_count`, so `/api/v1/cities` and `/api/v1/health`
> look fine while the city serves nothing.
>
> Run them against a scratch stack — its own Compose project name, its own
> volume, its own port — exactly as the 2026-11-24 verification run did. Two
> further consequences: a `db` run leaves the `phl` snapshot stale afterwards
> even on a scratch database, and `test_gold_invariants` has two tests
> (`test_hourly_per_capita_scheme_skipped_without_exposure`,
> `test_floor_follows_pull_coverage_not_stray_old_dates`) that fail against *any*
> database already holding real `phl` data — the collision, not a defect.

`requirements-dev.txt` adds only `pytest`; the runtime image deliberately
excludes it. Inside the container the entrypoint drops to the unprivileged
`safety` account, so running tests there needs `--user root --entrypoint sh`.

**One trap, met on the verification run.** `tests/test_joblock.py` takes the real
ETL advisory lock. If an ETL, `safety.ops` or `bootstrap` is running, two tests
fail with `assert 75 == 3` — a lock-contention artifact, not a defect. Both
passed once the ETL finished. Do not run the `db` tests concurrently with an
ETL.

### 4.2 The ones that matter most

Ranked by what breaks if they go red.

1. **`test_gold_invariants.py`** (31 tests, `db`) — the gold layer against real
   PostGIS on a synthetic city. This is the product's correctness: if the
   rollups are wrong, the map is confidently wrong and nothing else notices.
2. **`test_adapters.py`** (27) — characterisation tests for all six adapters'
   `normalize()`, against captured fixtures in `tests/fixtures/adapters/`. Catches
   a city silently changing its feed shape.
3. **`test_cells_endpoint.py`** (14) — `/api/v1/cells`: cached gzip bytes served
   without recompression, bbox and resolution handling. The hottest, most
   expensive endpoint.
4. **`test_routing_providers.py`** (41) — the three provider clients against
   answers captured from the live services (`tests/fixtures/routing/`). The
   largest single file, and the providers are outside our control.
5. **`test_directions_endpoint.py`** (17) + **`test_geocode_endpoint.py`** (24) —
   the routing endpoints end to end with providers stubbed, including the
   validation that produced the 422s in section 3.5.
6. **`test_migrate.py`** (5) — migration checksums and the advisory lock. The
   guard that makes applied migrations immutable.
7. **`test_retention.py`** (11) — the rolling year: cutoff arithmetic, silver
   deletion, bronze cleanup. Wrong here means unbounded growth or silently
   dropped data.
8. **`test_ratelimit.py`** (6) + **`test_security_headers.py`** (9) — the only
   protections on an unauthenticated public API. `test_ratelimit` specifically
   covers keying on the *proxy-resolved* client address, which is what makes the
   nginx `real_ip` configuration matter.
9. **`test_api_errors.py`** (5) — saturation and runaway queries answer 503 with
   `Retry-After` rather than hanging every endpoint including health.
10. **`test_withdrawn.py`** (20) + **`test_withdrawn_db.py`** (8) — records
    retracted upstream: window, outage guard, mode, deletion and recovery.

### 4.3 What the rest cover

- **Correctness of the pipeline:** `test_windows.py` (13) reporting and fetch
  windows; `test_ops_plan.py` (13) what convergence decides to run;
  `test_schedule.py` cadence arithmetic; `test_progress.py` (14) the backfill
  progress bar; `test_h3grid.py` cell geometry; `test_lax_crosswalk.py` (4)
  LAPD's legacy codes; `test_constants_parity.py` (6) that the serving layer's
  duplicated ETL constants have not drifted.
- **Serving layer:** `test_cache.py` (8) thread-safety, single-flight, byte
  accuracy; `test_provenance_cache.py` (3) refresh-stamped `/quality`;
  `test_route_queries_db.py` (4, `db`) the routing SQL.
- **Routing internals:** `test_routing_scoring.py` (20) activity scoring on
  synthetic cells; `test_routing_cache_budget.py` (14) TTL/LRU/single-flight,
  daily budget, circuit breaker; `test_routing_polyline.py` (7) polyline
  precisions; `test_shared_budget.py` (7) one allowance across replicas.
- **Operational machinery:** `test_bootstrap.py` (5); `test_joblock.py` (4,
  `db`); `test_schemawait.py` (3); `test_shards.py` (20) the multi-database
  split.
- **JS (81):** `directions.test.mjs`, `hours.test.mjs`, `html.test.mjs`
  (escaping), `progress.test.mjs`, `theme.test.mjs`, `breakpoint.test.mjs` — the
  pure frontend logic, no DOM or network — plus `basepath.test.mjs` (6), which
  reads `web/app.js` and `web/sw.js` as text the way `breakpoint.test.mjs` does:
  it exercises `basePath`, asserts the two copies of it are character-identical,
  and asserts no root-absolute `/api/` path or absolute `SHELL` entry has come
  back. That is the only guard on serving the app under a path prefix, and the
  failure it catches is silent — a rendered page with an empty map.

The pattern throughout: pure logic is tested directly, anything crossing the
network is tested against captured fixtures, and anything whose correctness is a
SQL property is tested against a real PostGIS behind the `db` marker. Code
comments and test docstrings cite requirement IDs (`F4`–`F20`) and design
sections (`S6`, `S13`) from `docs/DESIGN.md`, which is kept for exactly that
reason (section 5).

## 5. What was removed, and what was kept

Done — 102 files deleted. Nothing was archived; `origin/main` before this commit
holds all of it, and the Git section below records the commit to go back to.

**Removed from `deploy/` — 80 of 86 files.** All systemd units
(`deploy/systemd/`, 14) and the release-tree machinery they drove: `deploy.sh`,
`autodeploy.sh`, `promote.sh`, `install-deployer.sh`, `logs.sh`,
`migrate-layout.sh`, `setup-worktrees.sh`, `db-isolate.sh`, `os-isolate.sh`,
`deploy/lib/{install,release,backup,notify}.sh`,
`deploy/db/transfer-ownership.sql`, `deploy/git-hooks/` (3). All of
`deploy/k8s/` (24), `deploy/railway/` (9), `deploy/fabric/` (2). Also
`deploy/nginx/safety-dev.conf` — the second instance on the old host, which the
container deploy has no equivalent of.

**Kept from `deploy/` — 6 files**, listed in section 2.5:
`nginx/safety.conf`, `valhalla/{fetch,smoke,build}.sh`, `valhalla/regions.tsv`,
`lib/smoke.sh`. All four scripts were checked for dependencies on removed files
first; each is self-contained.

**Removed from `docs/` — 15 of 16 files.** `ARCHITECTURE.md`, `DEPLOY.md`,
`DEPLOYMENT.md`, `KUBERNETES.md`, `OPERATIONS.md`, `PHASE1.md`, `PHASE2.md`,
`RAILWAY.md`, `ui5/UI5_SPEC.md`, and `ui5/fonts/` (6 files, byte-identical
duplicates of `web/fonts/`).

**`docs/DESIGN.md` is kept** — your decision, and the right one. It is the
requirements specification the `F4`–`F20` and `S6`/`S13` identifiers throughout
the code comments and ~30 test docstrings refer to. One file, no runtime cost,
and without it a large amount of surviving commentary stops meaning anything.

**Removed `scripts/` — all 5.** `build_austin_crosswalk.py`,
`build_chicago_crosswalk.py`, `build_nibrs_crosswalk.py` were one-time
generators for the crosswalk CSVs, which are committed under `reference/`;
verified not imported by any runtime module. `fetch_valhalla_tiles.py` was the
container-host tile path, superseded by `deploy/valhalla/fetch.sh`.
`storage.py` was a disk-reclaim investigation tool.

**Removed at the root.** `.railwayignore`, and `.github/workflows/image.yml`
(built the ghcr image for Kubernetes and Railway, and asserted the existence of
files that are now gone).

**Put back since, deliberately.** `deploy/railway/` and `.railwayignore`, with
`railway.md` as their guide and `deploy/railway/fetch-tiles.sh` written new to
replace the tile downloader the prune removed (section 2.5). Railway is a
second deployment target, not a revival of the pruned platform sprawl: four
services, no cluster, and the city list is an argument because Railway will not
hold all six. `deploy/k8s/`, `deploy/railway/{TEMPLATE.md,make-template.sh,
down.sh}`, `deploy/fabric/` and the systemd release machinery stay gone.

**Known consequence, unchanged.** Surviving code comments still cite the removed
docs: 6 references to `docs/PHASE2.md`, 5 to the old `docs/DEPLOY.md`, 4 to
`docs/KUBERNETES.md`, 3 to `docs/OPERATIONS.md`, 2 to `docs/DEPLOYMENT.md`
*(measured)*. Those citations now point at nothing. The comments themselves are
substantial and worth keeping, so they were left alone rather than
bulk-rewritten; `docs/DESIGN.md` references are still live. Rewriting the dead
citations is a separate pass across `safety/` and has not been done.

`readme.md` was left in place untouched, to be rewritten separately.

## 6. Git

The running record. **Newest first.** Append an entry whenever you commit or
push (Rule 0b). An entry says what changed, why, and what a later reader would
otherwise have to rediscover.

### `DEPLOY.md` covers Windows as well as Linux

- **Branch:** `public-profile-and-shared-host-vhost`, on top of `9b953ae`,
  pushed to `main`.
- **Scope:** `DEPLOY.md` (381 → 658 lines), this file. **Documentation only** —
  no script, config or application change, and nothing in the repository behaves
  differently because of this commit.

`DEPLOY.md` was Linux-only by brief (rule 3, now amended). It is now
platform-split, and the split is the point: **the images are Linux containers,
so Windows runs them in the WSL 2 kernel** and from there the clone, the build,
`safety.bootstrap` and the smoke check are the same text. Section 1 is the
runtime per platform, sections 2–4 and 6 are shared, and only TLS and
scheduling fork again.

**Renumbered carefully.** Adding the runtime section pushed everything down one,
which would have broken the nine `DEPLOY.md 5a`–`5d` citations in this file (and
`readme.md`'s). So the old requirements section absorbed the runtime install as
`1a`/`1b`/`1c` and every later number stayed put: TLS is still 5, tiles still 4,
`smoke.sh` still 6. Worth knowing before adding another section — the letters
are load-bearing.

**The decisive fact, and it is not obvious.** **Docker Desktop is not supported
on Windows Server** — Docker's own requirements say so in as many words. So the
server path cannot be "install Docker Desktop": it is `wsl --install` (one line
on Server 2022/2025), `[boot] systemd=true` in `/etc/wsl.conf` so the engine can
run as a service, then the *same* Ubuntu `apt` sequence from 1a run **inside the
distro**. Windows 10/11 Pro with Docker Desktop is a separate subsection,
because that is a different product with different failure modes.

**Three Windows-only problems the Linux path never has**, all recorded in 1b/1c:

- **Nothing starts.** A WSL distro does not run until something starts it, and
  Docker Desktop starts at *sign-in*, not at boot — so an unattended reboot
  leaves the site down until somebody logs in. 1b registers a Task Scheduler job
  at system startup, as `SYSTEM`, that starts the distro, the daemon and the
  stack in one command.
- **Nothing outside can reach it.** WSL's default NAT makes a published port
  answer on the host's `localhost` but not from the network at all, so the
  firewall can be wide open and the site still unreachable. Either
  `networkingMode=mirrored` (documented for Windows 11 22H2+; verify it on your
  Server build) or `netsh interface portproxy` — and the proxy has to be
  re-applied every boot, because the VM's address changes.
- **WSL shuts itself down.** `instanceIdleTimeout` defaults to 15 s of idle, and
  the VM takes half the host's RAM. 1b sets `-1` and a fixed `memory=`.

**`deploy/valhalla/fetch.sh` does not work on Windows, and now there is an
answer.** Its atomic `current` symlink swap is the part NTFS will not carry. The
Windows tile instructions use `deploy/railway/fetch-tiles.sh` instead — written
for the Railway build stage, but it is just a verified downloader with no
symlinks, no root and no Docker — and point `VALHALLA_DATA_DIR` (already read by
`docker-compose.yml:100`, already documented at `.env.example:143`) at the
directory it fills. What that loses is the pre-swap smoke test and the
keep-previous rollback, so section 6 now also checks
`/api/v1/directions/status`.

**One reframe worth having in writing:** the *(measured)* 2026-11-24 figures were
taken on **Docker Desktop for Windows with a Linux engine**, not on a Linux
server — that was already in this file's deviations, but `DEPLOY.md` had read as
though Linux were the tested path. It now says which platform each claim comes
from, and section 8 is the list.

**Verified:** `VALHALLA_DATA_DIR` is read by compose and documented in
`.env.example`; `deploy/lib/smoke.sh` does use `curl` and `jq`; Docker Desktop's
`docker.exe` is where the Task Scheduler example says; this host reports engine
29.8.1 / Compose v5.5.1 / WSL 2 with Ubuntu. Docker's "not supported on server
versions of Windows" and Microsoft's `wsl --install` on Server 2022/2025,
`[boot] systemd=true`, `instanceIdleTimeout` and `networkingMode=mirrored` were
read from the current vendor docs, not recalled.

**Not verified: the whole of 1b.** No Windows Server, no WSL-hosted engine, no
startup task and no port proxy has been run. It is a plan assembled from vendor
documentation plus this project's own Windows measurements, and both `DEPLOY.md`
section 8 and the platform table say so in those words.

### Fix the Railway mount path, generate the API's domain, document every OS

- **Branch:** `public-profile-and-shared-host-vhost`, on top of `ffc0414`,
  pushed to `main`.
- **Scope:** `deploy/railway/up.sh`, `deploy/railway/db.Dockerfile`,
  `deploy/railway/fetch-tiles.sh`, `railway.md`, this file.
- **Found by deploying for real**, against Railway with CLI 5.80.2. The entry
  below shipped without that, and this is what it cost.

**`Invalid mount path` — Railway refuses a volume anywhere under `/var`.** The
first live run created the project and all four services and then died on
`volumeCreate` for the database. Probed against the live API: `/var/lib/postgresql/data`,
`/var/lib/postgresql` and `/var/lib` are all `BAD_USER_INPUT: Invalid mount
path`; `/data` and `/db` are accepted. The PostGIS image's own data directory
is therefore unusable as a mount point, whatever it used to be — so the volume
is at **`/db`** and `db.Dockerfile` sets **`PGDATA=/db/pgdata`**. Those two
have to agree, and must not be changed on a deployment that already holds data:
Postgres would `initdb` the new empty directory and silently serve nothing.
`PGDATA` stays a *subdirectory* of the mount for the original reason — a fresh
Railway volume contains `lost+found` and `initdb` refuses a non-empty
directory.

**The domain is generated before the builds, and printed last.** It used to be
created after all four deploys, so a failed build left the deployment with no
address at all and the URL was buried mid-screen. `ensure_domain()` now runs
before the builds (returning an existing domain rather than duplicating it,
which is what keeps a rerun safe), is retried afterwards if Railway would not
name a brand-new service yet, and the address is the **last line** the script
prints — the one line that survives a terminal full of build output.
`targetPort: 8080` is required on creation: a service with no deployment has
nothing for Railway to infer the port from.

**macOS and Linux are documented, and the script was hardened for them.**
`railway.md` now has per-OS install blocks (Homebrew / `railway.com/install.sh`
/ npm / Scoop, and `apt`/`dnf`/`pacman` for `jq`), a section on how to invoke a
bash script from PowerShell, Git Bash, or a Unix shell, and the npm
`allow-scripts` trap that blocks the CLI's postinstall — which is what
downloads `railway.exe`, so the install looks fine and the binary is missing.
Two code changes came out of it: **macOS's `/bin/bash` is 3.2**, which under
`set -u` treats an empty array expansion as an unbound variable, so
`fetch-tiles.sh` is back to `${auth[@]+"${auth[@]}"}` (it is empty whenever
`GITHUB_TOKEN` is unset — fine in the Debian build stage, fatal on a Mac); and
`up.sh` guards options that take a value, which previously exited silently
through `set -e` when `shift 2` ran out of arguments. Nothing in either script
needs bash 4.

**Verified live, this round.** Login, project creation, all four services, both
volumes at the corrected paths, variables, service settings, and the `db` and
`valhalla` builds — including **the real 1.1 GB tile download inside the image
build**, which the entry below lists as unverified:
`fetch-tiles: installed valhalla-tiles-20261206 in /data`, 1,153,536,000 bytes,
checksums verified, image exported. Every CLI flag and GraphQL operation the
script uses exists in 5.80.2 (`init`, `link`, `up --ci`, `api --variables
--compact`, `status --json`, `domain`, `restart`, `ssh`, `delete`).

**The deployment then came up, and everything above is now proven.** Measured
against the live site about 25 minutes after the `etl` service started, at the
generated domain (`api-production-6a730129.up.railway.app`, shape
`api-production-<id>.up.railway.app`):

| Check | Result |
|---|---|
| `/api/v1/health` | 200 in 0.29 s, `status: ok`, **378,353 incidents** |
| `GET /` | 200, 27,613 B — the UI |
| `/api/v1/cities` | `chi` 226,493 (902 r8 / 5,872 r9, 2025-12-10 → 2026-12-02), `phl` 151,860 (549 / 3,593, → 2026-12-09) — **those two and nothing else** |
| `/api/v1/cells?city=phl&resolution=8` | 200, 475,870 B in 0.32 s |
| `/api/v1/directions/status` | all four modes `available: true` |
| `POST /api/v1/directions` walk | 3 routes, each with its `activity` block (violent `mean_ratio` 0.977, `peak_ratio` 2.94) |
| `POST /api/v1/geocode` | "City Hall, Philadelphia" → 39.953129, -75.164202 |

So: `/db/pgdata` initialises on a Railway volume, the 24 migrations apply as
`safety_app`, the generated domain serves, Valhalla answers over the private
network with the baked-in tiles, and the activity annotation proves the gold
layer built. **`SHARD_CITIES` does what it was added for** — `phl` and `chi`
are enabled and the other four, including the `phl` row migration 006 leaves
on, are not loading. One thing to recalibrate: a full year of *two* cities
landed in well under an hour, so `railway.md`'s "about an hour per city" is
conservative rather than wrong.

**One self-inflicted failure worth not repeating.** That run exited **127**
with `up.sh: line 441: not: command not found`. Nothing was wrong with the
script: **the file was edited while it was running.** Bash reads a script
incrementally from a byte offset, so the edits moved the text under it and it
resumed parsing in the middle of a comment. All four builds had already
completed; only the closing domain-and-summary stage was lost, and
`up.sh --config-only` (which skips the builds) finished the job and created the
domain. Do not edit a shell script that is mid-run — copy it, or wait.

**Still not verified.** Nothing in `railway.md` was executed on macOS or
Linux. The two bash-3.2 hardening changes are reasoned, not tested on a Mac.
The retention prune, the hourly time-of-day layers and a second day's
incremental tick have not been observed on this deployment yet — they are
hours and a day away respectively.

### Deploy to Railway in one command, with the cities as arguments

- **Branch:** `public-profile-and-shared-host-vhost`, on top of `2564a16`, then
  **merged with `origin/main` and pushed to `main`**. See "what this push also
  landed" at the end of this entry.
- **Scope:** `deploy/railway/` (7 files, new), `railway.md` (new),
  `.railwayignore` (new), `.github/workflows/ci.yml`, `.gitattributes`,
  `.gitignore`, this file. **No application code, no schema, no frontend.**

A second deployment target, additive: nothing outside `deploy/railway/` depends
on it and the compose deploy is untouched. One command creates the project, the
four services, both volumes, every variable and setting, and the public domain:
`deploy/railway/up.sh phl chi sea`.

**Most of this is restored from before the prune, not newly written.** The
directory was deleted whole in `448fd1b` (section 5), so `git show
448fd1b^:deploy/railway/<file>` is the original of `up.sh`, `db.Dockerfile`,
`db-init.sh`, `start-api.sh`, `etl_tick.py` and `valhalla.Dockerfile`, and
`git show 448fd1b^:docs/RAILWAY.md` is the long-form document `railway.md`
replaces. That history also holds what was *not* restored and should stay gone:
`make-template.sh`, `TEMPLATE.md`, `down.sh`, and `up.sh`'s `--github` mode
(the one-click template it existed to generate is not being maintained; the
teardown is one `railway delete`, which `railway.md` gives). Those originals
were verified against Railway CLI 5.74.0 and the live GraphQL schema on
2026-11-14/16; that is why the GraphQL in `up.sh` is left alone.

**The city argument, and the trap under it.** Railway will not comfortably hold
all six cities — about 7 GB of database and hours of loading — so the city list
is an argument rather than a constant: bare ids (`up.sh phl chi sea`), repeated
`--city`, a comma list, or `--all`; validated against the six, deduped, and
re-sorted into the canonical order so a rerun that names them differently does
not look like a change. No cities named loads `phl` alone. `--months <n>`
shortens the first load, `--no-routing` drops the ~1.1 GB Valhalla build.

**A subset does not hold by itself.** `db/migrations/006_seed_source_registry.sql`
seeds the registry with `phl` **enabled** and the other five disabled, so on a
deployment of, say, `chi` alone, the worker's first tick would find Philadelphia
switched on and load a year of it too — silently, since nothing is wrong, just
more data than was asked for. `up.sh` therefore sets **`SHARD_CITIES`** on the
`etl` service to the same list as `BOOTSTRAP_CITIES`. `safety/bootstrap.py:123`
is the only reader of that setting in the codebase: it switches off every
enabled city the list does not name. Harmless with one database, because
`DB_SHARDS` is unset and `safety/shards.py` is never involved — it reads
`db_shards`, not `shard_cities`. Change the two variables together or the
subset leaks.

**`fetch-tiles.sh` is the one genuinely new file.** The tiles have to get into
the `valhalla` image at build time (Railway has no init container and no host
directory to mount), and the script that used to do it,
`scripts/fetch_valhalla_tiles.py`, was removed in the prune.
`deploy/valhalla/fetch.sh` is not a substitute: everything it does past the
download — the lock, the candidate container, the smoke test, the atomic
symlink swap, the restart, the rollback, the rejected-release list — is
meaningless inside a build stage. The new script is curl, jq and sha256sum
only. Two things in it that are easy to get wrong:

- **Resolve the tag through the API, never `/releases/latest`.**
  `.github/workflows/valhalla-tiles.yml` publishes with `--latest=false` on
  purpose (tiles are a data drop, not a version of the app), so
  `/releases/latest/download/…` hands back an application release or a 404.
- **The release carries exactly three assets** and `SHA256SUMS` covers two of
  them (`deploy/valhalla/build.sh:281` — `valhalla_tiles.tar`, `valhalla.json`;
  not `cities.txt`, which is an artifact and not published). So a plain
  `sha256sum -c SHA256SUMS` in the download directory is right, and adding a
  fourth file to the download would break it.

**Two corrections made while writing the document.** `python -m safety.etl.run
prune --all` means *all cities*, not "all of one city's data" — there is no
one-command city delete, and `/api/v1/cities` keeps listing a city for as long
as it has a `gold.city_snapshot` row, so a city switched off stays on the map,
frozen, until the rolling year ages it out. `railway.md` says that instead.
And `.gitattributes` gained `*.Dockerfile text eol=lf`: the existing
`Dockerfile` line matches that name exactly, not `db.Dockerfile`, and a `RUN`
line checked out with CRLF fails inside the build the same opaque way
`docker-entrypoint.sh` does.

**CI.** `deploy/railway/*.sh` is back in the `bash -n` and `shellcheck` steps
and `etl_tick.py` is in the byte-compile. The lint steps enumerate paths, so a
glob matching nothing fails the step — that is why they have to be edited with
every prune and every new script.

**Verified:** argument parsing, validation, dedupe, ordering and the defaults,
against a stand-in `railway` CLI; the jq variable payloads for all three
services; `bash -n` on every deploy script and `compileall` on `etl_tick.py`;
`fetch-tiles.sh` end to end against the live release
`valhalla-tiles-20261206` with the 1.1 GB tar stubbed — the lookup resolved,
both small assets downloaded and verified, and a corrupt tar was correctly
rejected as a checksum mismatch.

**Not verified, plainly.** Nothing ran against a live Railway project: no
project was created, no image built, no 1.1 GB download performed, and the
`valhalla` build stage has never been executed. `shellcheck` could not be run
locally either (no binary on this host), so the lint step it was just added to
is first exercised by CI. `railway.md` ends with this same list, for whoever
deploys it.

**What this push also landed.** The three commits the entries below describe as
unmerged — `3c08889`, `ffdc88b`, `2564a16` (the `public` profile, the
path-prefix fix, the `PUBLIC_HOST` interpolation fix) — went to `origin/main`
with this one. Their "unmerged" notes are historical from here on, and the
correction in the entry below about `origin/main` still being at `9f4081e` is
discharged.

It is a **merge**, not a fast-forward: `origin/main` had moved to `4d8c21e`
(PR #30, `docs/Technical_Documentation_v3.2.pdf` — a PDF and nothing else)
while this work was in progress, so the branch was merged with it and the merge
pushed to `main`. No conflict and no overlap with anything here; the only
reason it is worth recording is that `main`'s history is not linear across this
point, so `git log --first-parent main` is the readable view.

### Stop the `public` profile's hostname gating every other command

- **Branch:** `public-profile-and-shared-host-vhost`, on top of `ffdc88b`.
- **Scope:** `docker-compose.yml` (the one line), `.env.example`, this file.

`PUBLIC_HOST` was `${PUBLIC_HOST:?set PUBLIC_HOST in .env, …}`. **Compose
interpolates the whole file before it looks at profiles**, so a required
variable on the profile-gated `proxy` service aborts *every* command in the
project. On the target host — which never starts `proxy`, because the school's
nginx owns `:80` and `:443` — `docker compose up -d --build api` failed with
`required variable PUBLIC_HOST is missing a value` and could not deploy at all.
`logs` and `ps` would have failed the same way.

It is `${PUBLIC_HOST:-}` now. Unset, the nginx template renders a `server_name`
the image will not accept and `proxy` fails to start — the same error, at the
only moment it is the right one. Verified by rendering
`docker compose config` in an isolated project directory with the variable
genuinely unset: exit 0, no interpolation error, and `config --quiet` still
clean in the repo with it set.

**`PUBLIC_HOST` is a bare hostname, and it is easy to read as a URL.** It
becomes nginx's `server_name` and certbot's `-d`; a scheme, port or path is
rejected by both. `roadrunner.cs.wcupa.edu`, never
`http://roadrunner.cs.wcupa.edu/safety/`. The path prefix is a property of the
vhost in front of the app (`DEPLOY.md` 5d), not of this value — and on that path
the `public` profile is unused, so the right setting there is to leave it unset.
`.env.example` now says all of this at the key.

**Found by deploying, not by review.** `docker compose config` on a machine
whose `.env` happens to set `PUBLIC_HOST` is silent about it, which is why the
previous commit shipped it.

### Serve the app under a path prefix, and drop the `:8443` vhost

- **Branch:** `public-profile-and-shared-host-vhost`, on top of `3c08889`.
- **Scope:** `web/app.js` (+27), `web/sw.js` (+30), `tests/js/basepath.test.mjs`
  (new, 6 tests), `deploy/nginx/safety-subpath.conf` (new),
  `deploy/nginx/safety-8443.conf` (deleted), `DEPLOY.md` (+58),
  `.github/workflows/ci.yml` (+1), `readme.md`, this file.

**The bug, and why it read as a database failure.** The app is live at
`http://roadrunner.cs.wcupa.edu/safety/` — a path prefix on the host's existing
nginx, not the `:8443` listener the entry below planned. The page loaded and the
map was empty. Measured against the live site before changing anything:

| URL | Result |
|---|---|
| `/safety/` | 200, 26,901 B — the UI |
| `/safety/api/v1/health` | 200, `status: ok`, **728,246 incidents** |
| `/safety/api/v1/cells?city=phl&resolution=8` | 200, **475,864 B in 0.47 s** |
| `/api/v1/health` | **404, from the outer site's nginx** |

So the database, the pool and the gold layer were all fine. `index.html` asks
for every asset relatively (`app.js`, `styles.css`, `vendor/…`), so the shell
followed the prefix on its own — but `web/app.js:13` was `const API =
"/api/v1"`, root-absolute, so every fetch went to the origin root and collected
the other application's 404. **A healthy API and a blank map is this failure's
signature; it does not look like a client-side bug and it is one.**

**The fix is `basePath`**, duplicated character-for-character in `web/app.js`
and `web/sw.js`:

```js
function basePath(url) { return new URL(".", url).pathname.replace(/\/$/, ""); }
```

`""` at an origin root, `"/safety"` under a prefix, no trailing slash either
way. app.js reads it off `document.currentScript.src` — the script's own URL,
which `index.html` loads relatively, so it already carries the prefix whatever
path the page was opened at (the `location.href` fallback is for a page served
without `currentScript`; both give the same answer at the app root). Every API
URL in app.js is built from the one `API` constant, so that is the only line
that had to change. At the origin root `BASE` is `""` and the strings are
byte-identical to what they were.

**`sw.js` was the non-obvious half.** Its `SHELL` and navigation fallback are
already relative (`"./"`), resolved against the worker's own URL, so those
followed the prefix for free. But `handledHere()` decided what to leave alone by
absolute path — `path.startsWith("/api/")` — and that does **not** match
`/safety/api/v1/cells`. Under the prefix the worker would have cached every data
response as part of the app shell and replayed it as an offline fallback: stale
incidents served as if live, which is the exact thing the file's header says it
refuses to do. The tests are now `${BASE}/api/`, `${BASE}/docs`,
`${BASE}/openapi.json`, and `CACHE_NAME` goes `v6` → `v7` to retire any shell a
client already polluted.

**`deploy/nginx/safety-subpath.conf` replaces `safety-8443.conf`,** which is
deleted along with every reference to port 8443 — the alternate-port idea is
abandoned, not parked. The new file is two `location` blocks to paste into a
vhost this app does not own, and the deployment rests on two independent halves:
the **trailing slash** on `proxy_pass http://127.0.0.1:8000/` strips the prefix
before the app (which is mounted at `/`) sees it, and `basePath` puts the prefix
back on the API URLs. Each half fails silently without the other — no slash is
404 on everything, no `basePath` is the blank map above. `DEPLOY.md` 5d is the
install, and it says to verify with a `cells` call from *off* the host, because
`curl` on loopback exercises neither half.

Two things the prefix path does not get, both recorded in the file and in
`DEPLOY.md` 5d: `limit_req` (the zones must be declared in `http {}`, a
root-level edit to a file owned by someone else — so nothing throttles a
~430 KB endpoint on an unauthenticated API), and FastAPI's `/docs`, whose HTML
asks for `/openapi.json` at the origin root and would need `root_path` set.
Neither affects the frontend.

**Verified:** `node --test tests/js/*.test.mjs` → **81 pass** (75 + 6 new);
`node --check` clean on `web/app.js` and `web/sw.js`, and `sw.js` is now in
CI's `node --check` list, which it was not. The Python suite was **not** run —
the host Python still has no project dependencies (`pytest --collect-only` dies
with 29 collection errors) and no Python file was touched. **Not verified: the
running deployment.** The fix is in the tree, not on the server; the server is
still serving the old `app.js` until it is redeployed, and `nginx -t` has never
been run against `safety-subpath.conf` — that needs root on the host.

**One correction to the entry below:** it claims **Branch: `main`, pushed to
`origin/main`**. That is wrong. `3c08889` is on
`public-profile-and-shared-host-vhost`, pushed to that branch only; `origin/main`
is still at `9f4081e`. Both that commit and this one are unmerged.

### Add the `public` profile, and a minimal vhost for a shared host

- **Branch:** `public-profile-and-shared-host-vhost`, pushed there (**not**
  `main` — see the correction in the entry above).
- **Scope:** `docker-compose.yml` (+128), `DEPLOY.md` (+138), `.env.example`
  (+24), `deploy/nginx/safety-proxy.conf.template` (new),
  `deploy/nginx/safety-8443.conf` (new, **deleted again** in the entry above —
  the `:8443` path was abandoned), `deploy/nginx/safety.conf` (+10),
  `tests/test_security_headers.py`, this file. No application code.

Two ways to put this on the internet, because the first one does not work
everywhere. The `public` profile (`proxy` + `certbot`, `DEPLOY.md` 5a) owns
`:80` and `:443` and issues its own Let's Encrypt certificate — the right
answer on a machine this app has to itself, and the only one on Windows.
A second file covered the case it cannot: a shared host whose nginx already
serves something else on `:443`. That file was an alternate-port listener; it is
gone, replaced by the path-prefix config in the entry above.

**The actual target host, measured 2026-12-01.** `roadrunner.cs.wcupa.edu`
(204.108.163.6, and IPv6 `2605:0:103:200:144:26:62:133`). Findings a later
reader would otherwise re-derive:

- SSH is on **54322**, not 22; 22 is filtered.
- Host nginx **1.18.0 (Ubuntu)** already holds `0.0.0.0:80` and `0.0.0.0:443`.
  Two vhosts: `cbt-lab` (an unrelated app, basic auth, realm
  `AGLLM Teacher Review`) and `default`. So the `public` profile **cannot run
  here** — it would collide on both ports. This is why 5b, not 5a.
- `:80` is reachable from off-campus and `/.well-known/acme-challenge/` returns
  a plain nginx 404, so HTTP-01 issuance *would* work if a hostname were
  available. A bare-IP request to `:80` gets a 403 from something with no
  `Server` header; a request with a real `Host` gets nginx's 200 welcome page.
  Diagnose `:80` with the `Host` header set, or the 403 will mislead you.
- The TLS certificate is **not** certbot's and nothing renews it: SSL.com,
  `CN=roadrunner.cs.wcupa.edu`, SAN that one name only, expires 2027-05-26, at
  `/etc/ssl/{certs,private}/2026/roadrunner_cs_wcupa_edu.{pem,key}`, configured
  in `sites-available/default`. **The path is year-stamped and rotated by
  hand** — `default.bak-2025` sits beside it. Anything that names that path
  breaks at the next rotation; the path-prefix config avoids the problem
  entirely by reusing the `default` vhost's own certificate directives rather
  than repeating them.
- Because the SAN holds one name and `:443` at it is taken, there is no spare
  hostname and no second vhost to be had. That is what forces a path prefix
  under the existing one — see the entry above.

**`TRUSTED_PROXY_IP` is the trap on the host-nginx path, and `127.0.0.1` is the
wrong answer.** `FORWARDED_ALLOW_IPS` was a hardcoded `127.0.0.1`; it is now
`${TRUSTED_PROXY_IP:-172.28.0.2}`, defaulting to the `proxy` container on the
`edge` network. Neither value is right for host nginx: the API's port is
*published by Docker*, which rewrites the source address, so uvicorn sees the
bridge gateway and not loopback. Read it off the container
(`docker compose exec api sh -c 'ip route | head -1'`) and set it in `.env`.
Wrong value and `safety/api/ratelimit.py` keys every visitor into one bucket.

**A shared-host config is deliberately smaller than `safety.conf`,** and the
reasoning carried over to `safety-subpath.conf`. `gzip` is dropped because the
app already compresses (`GZipMiddleware`, and `/api/v1/cells` is cached
pre-gzipped) — a second pass buys nothing. The `upstream` block is dropped for
one backend, at the cost of keepalive reuse. **`limit_req` is dropped and that
is a real loss**: the zones must be declared in `http {}`, which is a second
file and a second root edit, and without them nothing throttles a ~430 KB
endpoint on an API with no authentication. Add them before this is more than a
demo.

**One test was wrong, not merely affected.**
`test_docs_get_their_own_policy` fetched `/docs` from `main.app`, which
registers that route at import time from `settings.enable_docs` — so the test
was a function of the machine's `.env` and went red on any instance configured
for public exposure (5a sets it false). The policy choice lives in
`security._is_docs` and depends on nothing but the path, so it now runs the
middleware over a probe app that always has the route, and additionally asserts
the app policy still applies off that path — which is what makes the jsdelivr
allowance docs-specific rather than a hole in the CSP.

**Not verified.** The tests were not run for this commit: the host Python has no
project dependencies installed and the local stack was down. The change is
config, documentation and one test rewrite, with no application code touched;
CI is the gate. No nginx config from this commit was ever loaded on the target
host — that needs root there.

### Build the DSN as keyword/value, not a URL

- **Branch:** `main`, pushed to `origin/main`. Committed first on
  `prune-for-delivery` as `e8e03b5`, then cherry-picked onto `main`.
- **Scope:** `safety/config.py`, `tests/test_api_errors.py`,
  `tests/test_shards.py`, `DEPLOY.md`, `CLAUDE.md`. No schema, ETL or frontend
  change.

**`prune-for-delivery` is gone, and `main` is now the working branch.** The
branch was merged as PR #27 (`073cf02`, "Prune for delivery") — a **squash**
merge, so `448fd1b`, `a6d0891` and `ae8ee8a` are *not* ancestors of `main` even
though all of their content is. Two things follow for anyone reading the three
entries below this one: the SHAs they cite exist only in the PR's history on
GitHub, and the "merge or rebase onto `origin/main` first or `2d5c6d9` is lost"
warning in the bottom entry is **discharged** — the squash landed on top of
`2d5c6d9`, so the close-buttons fix is present (verified:
`git diff ae8ee8a origin/main` is exactly that commit's 17 lines across
`web/app.js`, `web/index.html` and `web/styles.css`). The branch was then
deleted locally and on the remote. A local tag `prune-for-delivery-orig` points
at `e8e03b5` on this machine only; it is the last pointer to the pre-squash
SHAs and nothing on the remote keeps them.

**The bug.** `Settings.dsn_for` interpolated a `postgresql://` URL, which
requires the password to be percent-encoded, and `DEPLOY.md` told you to
generate one with `openssl rand -base64 36` — base64 emits `/` and `+`. An
unescaped `/` terminates the URL authority, so libpq parsed `user` as the
**host**, the first half of the password as the **port**, and the rest plus
`@db:5432/safety` as the **dbname**. It surfaced as `failed to resolve host
'safety'`, `Servname not supported for ai_socktype`, then
`PoolTimeout: pool initialization incomplete after 30 sec` and
`Application startup failed` on a loop — seven restarts, with nothing anywhere
in the message naming the password. `dsn_for` now returns
`psycopg.conninfo.make_conninfo(...)`, which quotes every value itself, so no
character in a password, user or dbname can reshape the DSN.

`DEPLOY.md` now says `openssl rand -hex 32`, which is what `.env.example:7`
always said. The two documents disagreeing is what produced the bad password.

**Two tests asserted the URL's shape** and had to change with it — both were
testing the serialisation, not the behaviour:
`test_api_errors.py` asserted `":x@" in dsn`, and `test_shards.py:144` asserted
`"@safety-db1-rw:" in dsn`. Both now parse with `conninfo_to_dict` and compare
fields. Added `test_dsn_survives_url_hostile_password_characters`, which
round-trips a password containing `/ + = @ : \ '` and a space and checks all
five fields come back intact — the non-db count goes 413 → 414.

**A second, independent trap, worth knowing before you touch `.env`.** The
PostGIS image honours `POSTGRES_PASSWORD` **only at `initdb`, on an empty data
directory**. Editing it and recreating the container does nothing to an existing
volume — the role keeps its old password and every connection fails
authentication. That is what had actually broken this instance: `.env` was
edited 2026-11-25 15:01 and `safety_db` recreated 15:04, but the volume dates
from 2026-09-04. Fix is `ALTER USER`, now a row in `DEPLOY.md`'s troubleshooting
table. Symptom to recognise: the frontend still loads and looks alive because
`web/sw.js` serves the cached shell with no backend behind it, so an
unauthenticated API reads as an empty database.

**Data lost, and how.** Verifying this, the `-m db` suite was run against the
populated dev database and destroyed two cities: `chi` silver 225,702 → 0, `phl`
352,472 → 400 fixture rows, total 924,950 → 347,176. `aus`, `dc`, `lax`, `sea`
untouched. No bronze snapshots existed in either `/data/bronze` or
`./data/bronze`, so there was no reprocess path and both cities needed a
12-month re-backfill from the portals. Section 4.1 now carries this as a
blockquote warning; the short version is that `test_retention.py` runs the real
prune and `test_gold_invariants.py` builds its synthetic city under
`source_id = 'phl'`. Run `db` tests on a scratch stack only.

The two `test_gold_invariants` failures that remain against a database holding
real `phl` data (`test_hourly_per_capita_scheme_skipped_without_exposure`,
`test_floor_follows_pull_coverage_not_stray_old_dates`) were confirmed
pre-existing by stashing this change and re-running: identical failures at
`HEAD`, 2 failed / 56 passed either way.

### Rewrite the README against the pruned tree

- **Branch:** `prune-for-delivery`. Pushed to `origin/prune-for-delivery`.
- **Scope:** `readme.md` only — 525 lines to 422, +307/−410. No code touched.

The README documented a system that no longer exists: two instances (prod and
dev) on one home server, a root systemd autodeploy timer gated on the `ci` check,
`deploy/promote.sh`, Railway, Kubernetes, `db-isolate.sh`, nightly systemd
backups, and a documentation set of nine files. Sections 8 through 13 were
almost entirely about that machinery.

**Removed:** the Railway and Kubernetes deployment paths; the systemd deployer,
candidate ports 18000/18001, promotion and rollback flow; prod/dev dual
instances and `safety_dev`; the host backup scheme; the `COMPOSE_PROJECT_NAME`
and `API_PORT`-via-systemd configuration notes; the doc-link table's seven dead
entries; "What GitHub alone cannot restore"; the "Known doc and config drift"
list (most of it referred to deleted files); the "Unverified without root"
list; and the live `ddns.net` URLs, since the deployment target is now
undetermined and asserting a URL nobody re-checked is how the old drift started.

**Corrected — these were wrong, not merely obsolete:**

- "Applied 17 migration(s)", "18 checksummed", "001–019" → **24**, everywhere.
- "116 Python tests (21 deselected) and 6 JS tests" → **413 non-db, 58 db, 75
  JS**. The old figures predated a large amount of the suite.
- "MapLibre … (unpkg)", "SRI-pinned CDN scripts", "the browser loads unpkg and
  CARTO" → vendored, and the CSP now permits no third-party script origin.
- "`docker-compose.yml` — the PostGIS container (the only service)" → three
  services, and `Dockerfile` described as an "alternative target; unused by the
  server, not built in CI" is now *the* deployment.
- "It waits up to 30 s for its pool" → `wait_for_db` is 30 attempts at 2 s, so
  **60 s**. Checked against `safety/db.py:28` rather than carried over.
- Dead-code note claiming `/api/v1/cells/lookup` is unused by the frontend: that
  route does not exist. The live route list is 13 — 9 in `main.py`, 4 in
  `directions.py`. `deploy/nginx/safety.conf` still mentions `/cells/ring` and
  `/cells/lookup` in a comment; its `location` matching is unaffected.
- The `safety.etl.run` subcommand list was missing four. Taken from `--help`:
  backfill, incremental, reprocess, census, release-geometry, gold, prune,
  safety, hourly, safety-compare, enable, weights, status, log.

**Verified rather than assumed.** Two claims inherited from the old README were
checked against the source before being kept: that the cities endpoint lists
every city with a `gold.city_snapshot` row regardless of `enabled` (true —
`repository.py:389` joins the registry and selects `enabled` as a field, with no
`WHERE` on it, which is why the Austin gate matters), and `wait_for_db`'s
timeout (wrong, corrected above). Every file path the README links to was
confirmed to exist.

**New, and worth knowing:**

- **Backups are now a documented gap, not a feature.** The nightly `pg_dump`
  lived in the removed systemd units. Nothing replaced it. This is the largest
  operational regression from the prune and the README says so plainly.
- **The API connects as a database superuser.** `POSTGRES_USER` is created as
  one by the PostGIS image. The old host deployment split this into a
  non-superuser owner role via the now-deleted `db-isolate.sh`; the container
  deployment never did. Recorded under Security.
- The MapLibre 5.9.0 XSS advisory (GHSA-jrc7-96c5-q579) is **unchanged by
  vendoring** — same version, different origin. Kept as an open item.
- The no-root deployment constraint (needs `uidmap` plus an `/etc/subuid` range,
  both administrator-only) is recorded under Known gaps, because the intended
  target host cannot run Docker without it.

### Prune to the container deploy, and vendor the CDN libraries

- **Branch:** `prune-for-delivery`, cut from `main` at `051bf37`.
- **Commits:** `448fd1b` (the prune and the vendoring) and the small commit that
  added these two lines. Pushed to `origin/prune-for-delivery` on 2026-11-24;
  not merged, and `main` is untouched. No pull request was opened.
- **Before merging:** this branch does not contain `origin/main`'s `2d5c6d9`
  ("Add close buttons to the Near me and Cities panels"). Merge or rebase onto
  `origin/main` first or that fix is lost — see the last trap in this entry.
- **Scope:** 102 files deleted, 9 modified, 6 added. The repository goes from 279
  tracked files to 177 plus `web/vendor/` and the two new documents.
- **Verified:** the pruned tree was built and run from a clean copy before
  committing — image builds, 24 migrations apply to an empty PostGIS,
  `smoke.sh` passes, the three vendored assets serve 200 from this origin, the
  CSP carries no third-party script origin, and **546 tests pass** (413 non-db,
  58 db, 75 JS). The full data and routing path (38,076 live Philadelphia
  incidents, all four direction modes through Valhalla and Transitous) was
  verified earlier on identical application code; the prune touched no file
  under `safety/etl/` or `safety/routing/`.

**Added**

- `CLAUDE.md`, `DEPLOY.md` — this document and the bare-server deploy guide.
- `web/vendor/{maplibre-gl.js,maplibre-gl.css,h3-js.umd.js}` — see below.

**The unpkg dependency is gone.** `web/index.html` loaded maplibre-gl 5.9.0 and
h3-js 4.2.1 from `unpkg.com`, pinned with subresource integrity. SRI protects
the *bytes*, not *availability*: an unpkg outage, or a client network with no
route to it, left the page with no map at all. The three files are vendored
under `web/vendor/` and served from this origin. On vendoring, each download's
SHA-384 was checked against the `integrity` attribute it was replacing and all
three matched exactly, so the vendored copies are provably the same builds that
were being loaded. Consequences, all in this commit:

- `web/index.html` — local `vendor/` paths; `integrity`/`crossorigin` dropped
  (meaningless same-origin); the `<head>` comment rewritten to explain the
  change and how to bump a version.
- `safety/api/security.py` — `script-src` and `style-src` are now `'self'` with
  no `https://unpkg.com`. **No third-party script origin is permitted at all.**
- `tests/test_security_headers.py` — asserted the old
  `script-src 'self' https://unpkg.com` string; now asserts `script-src 'self'`
  and that `unpkg.com` appears nowhere in the policy.
- `web/sw.js` — the three files joined the cached shell, so the map now also
  survives going offline after one load; `CACHE_NAME` bumped `v5` → `v6` to
  retire the old shell. Its "deliberately not cached" note was rewritten: that
  list existed *because* the libraries were cross-origin.
- `web/sw-register.js` — stale "'self' and unpkg" comment corrected.
- `.github/workflows/ci.yml` — new step re-checks all three SHA-384 hashes and
  fails if `index.html` mentions unpkg again.

`basemaps.cartocdn.com` remains and cannot be vendored — it is basemap imagery,
not code. With it unreachable the hexagons and all data still draw.

**`docker-compose.yml` gained the `api` service.** It defined only `db` and
`valhalla`, so there was no way to clone, compose and have the site running —
the API came from the systemd release tree. The new service builds from the
local `Dockerfile`, overrides `POSTGRES_HOST=db` and
`VALHALLA_URL=http://valhalla:8002` (the `.env` values name host-published
loopback ports that do not exist inside the container), mounts the named volume
`safety_bronze` at `/data/bronze`, publishes `127.0.0.1:8000`, gates on the
database healthcheck, joins both the default and `routing` networks, and
healthchecks `/api/v1/health`.

**`.github/workflows/ci.yml` was trimmed, not just edited.** It referenced
pruned files and would have gone red on the first push. Removed: the
byte-compile of `deploy/railway`; the `bash -n`/`shellcheck` sweeps over
`deploy/{,lib/,k8s/,railway/,git-hooks/}`; the superuser-to-owner role dance
(`deploy/db/transfer-ownership.sql`, the base-schema-from-`main` check, the P2
superuser-migration self-test), which modelled the systemd host where migrations
ran as a non-superuser owner role — the container deploy connects as one role;
and the previous-commit-on-the-migrated-schema check, which existed for the old
in-place rollback. Kept and retargeted: compile, imports, both pytest passes,
the JS tests, migrate twice for idempotency, partition creation, the ETL log
query, and `smoke.sh`. The job id and name stay `ci` — branch protection refers
to them.

**Traps recorded while doing this work**

- `tests/test_joblock.py` takes the **real** ETL advisory lock. Run it while an
  ETL, `safety.ops` or `bootstrap` is running and two tests fail with
  `assert 75 == 3`. That is lock contention, not a defect (section 4.1).
- A local uncommitted fix in `deploy/railway/up.sh` (exporting
  `MSYS_NO_PATHCONV=1` so Git Bash on Windows stops rewriting container mount
  paths) was discarded with the rest of `deploy/railway/`. Recorded here in case
  the Railway path is ever revived.
- `main` was one commit behind `origin/main` (`2d5c6d9`, "Add close buttons to
  the Near me and Cities panels") when this work started. The branch was cut
  from the local `051bf37`, so **that commit is not an ancestor of this branch**
  — merge or rebase onto `origin/main` before delivery.
