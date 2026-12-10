# Deploying to Railway

The whole site — database, API, frontend, routing and the data pipeline — on
[Railway](https://railway.com) in one command, with a public HTTPS address.
You choose which cities to load, because a rolling year of all six is about
7 GB of database and a first load of several hours, which is more than a
Railway service comfortably holds.

```bash
railway login
deploy/railway/up.sh phl chi            # the cities you want, one per argument
```

Everything below is the long version of those two lines.

---

## 1. Install what it needs

| Tool | Why | Install |
|---|---|---|
| `git` | the checkout, and `bash.exe` on Windows | `winget install Git.Git` |
| Node + npm | the Railway CLI installs through it | `winget install OpenJS.NodeJS.LTS` |
| `jq` | the script reads Railway's answers with it | `winget install jqlang.jq` |
| Railway CLI | everything else | `npm install -g @railway/cli` |

`curl` and `openssl` are also required and both come with Git for Windows.
On Linux or macOS use your package manager instead; nothing else differs.

**Close the terminal and open a new one after installing** — a window that was
already open does not see the new `PATH`, and that is almost always what a
"command not found" right after installing means.

Then get the code:

```bash
git clone https://github.com/ryanfio15/Crime-Prevention-and-Personal-Safety-Application.git
cd Crime-Prevention-and-Personal-Safety-Application
```

Run every command below from that directory.

> **On Windows**, run the deploy script through Git's bash — PowerShell cannot
> run a shell script itself:
>
> ```powershell
> $bash = "C:\Program Files\Git\bin\bash.exe"
> & $bash deploy/railway/up.sh phl chi
> ```
>
> `Test-Path $bash` must print `True`. Everything after `& $bash <script>` is
> passed to the script untouched, and any variable you set with `$env:` reaches
> it. In a Git Bash window, or on Linux and macOS, drop the `& $bash` prefix.

## 2. Log in

```bash
railway login          # opens a browser; --browserless on a machine without one
railway whoami         # check it is the account that should own the project
```

That login is the whole credential — there is no token to create or paste. Two
exceptions:

- **No browser (CI, a server):** export `RAILWAY_API_TOKEN`, an *account* token
  from [railway.com/account/tokens](https://railway.com/account/tokens).
- **`RAILWAY_TOKEN` already set** (from a Railway CI snippet): unset it. It is a
  *project* token and cannot create projects or services, so `up.sh` stops
  before it changes anything and tells you to clear it.

The account needs a payment method: the database and the API are always on.

## 3. Deploy

```bash
export SOCRATA_APP_TOKEN=...            # optional, faster first load; skip if you have none
deploy/railway/up.sh phl chi
```

Pick cities by passing their ids, in any order, as separate arguments:

| Id | City | Id | City |
|---|---|---|---|
| `phl` | Philadelphia | `lax` | Los Angeles |
| `chi` | Chicago | `dc` | Washington DC |
| `sea` | Seattle | `aus` | Austin |

```bash
deploy/railway/up.sh                    # no cities named -> phl alone
deploy/railway/up.sh sea                # one
deploy/railway/up.sh phl chi sea lax    # four
deploy/railway/up.sh --all              # all six: ~7 GB of database, hours of loading
deploy/railway/up.sh --cities phl,chi   # same thing, comma-separated, for scripts
```

Budget roughly **1.2 GB of database and about an hour of loading per city**.
Other options:

| Option | Effect |
|---|---|
| `--all` | All six cities |
| `--months <n>` | How deep the first load goes (default 12). `--months 3` is much faster and much smaller, and the pipeline fills the rest in as it runs |
| `--no-routing` | No `valhalla` service. Drive, walk and bike directions show as unavailable; the map, search and transit directions still work. Skips the slowest build (~1.1 GB of tiles) |
| `--config-only` | Re-apply settings and variables without rebuilding anything |
| `--name <name>` | Project name for a new project (default `safety-map`) |
| `--workspace <id>` | Railway workspace for a new project |

The script runs for 10–20 minutes and prints a `==>` heading per stage:
project, services, variables, service settings, a build per service, then the
public URL. It ends with `Done.` and the site's address. **If it stops before
`Done.`, nothing further runs on its own** — fix what it printed and run the
same command again. A rerun picks up the same project and skips whatever
already exists.

It creates four services, two volumes and one domain:

| Service | Built from | Volume | Public |
|---|---|---|---|
| `db` | `deploy/railway/db.Dockerfile` — PostGIS 17-3.5, app role `safety_app` | `/var/lib/postgresql/data` | no |
| `api` | `Dockerfile` — waits for the database, migrates, serves the site and API | — | **yes** |
| `valhalla` | `deploy/railway/valhalla.Dockerfile` — routing, tiles in the image | — | no |
| `etl` | `Dockerfile` — `etl_tick.py --loop`, a tick at start then hourly at :20 UTC | `/data` (bronze snapshots) | no |

## 4. Watch it come up

```bash
railway logs --service db          # "database system is ready to accept connections"
railway logs --service valhalla    # the long build: ~1.1 GB of tiles
railway logs --service api         # waits for db, applies 24 migrations, then uvicorn
railway logs --service etl         # the data worker
```

Ctrl+C only closes the log view; it never stops a service. Expect, over roughly
10–25 minutes: `db` runs `initdb` on the empty volume (several minutes), then
`api` logs `database not ready (attempt N/600)` until it is up, migrates and
serves, and `etl` logs `worker started: a tick now, then hourly at :20 UTC`.

## 5. Check the site

```bash
railway domain --service api                  # the address, if you lost it
curl https://<address>/api/v1/health          # status: ok
curl https://<address>/api/v1/cities          # one entry per city, once loaded
```

(In PowerShell use `Invoke-RestMethod`, not `curl` — PowerShell's `curl` is a
different command.)

The map loads straight away and shows a progress bar; there is no data yet.

## 6. Check the right cities are loading

The worker's first tick is what enables them. In `railway logs --service etl`:

```
etl_tick: worker started: a tick now, then hourly at :20 UTC
etl_tick: ... bootstrap=yes, ops=yes, incremental=yes (due cities only), hourly=yes
etl_tick: running safety.schemawait --timeout 1800
etl_tick: running safety.bootstrap --skip-migrate --skip-converge   <- enables your cities
etl_tick: running safety.ops                                        <- the load begins
```

Then:

```bash
railway ssh --service api -- python -m safety.etl.run status
```

Exactly the cities you asked for should be listed as enabled. `bootstrap=yes`
appears on the first tick only — it writes a marker on the volume, so a city
switched off later is not switched back on.

Nothing else has to be started. Each city appears on the map as soon as its own
load finishes, and from then on the worker ticks hourly: pulling what is due,
rebuilding the rollups, and deleting anything older than a year.

---

## Adding or removing a city

Rerun with the list you want. Data, passwords and volumes are kept.

```bash
deploy/railway/up.sh phl chi sea        # was phl chi; sea is new
railway ssh --service api -- python -m safety.etl.run enable --city sea
```

The second command is needed because the bootstrap marker makes the first tick
a once-only event — the deploy updates `BOOTSTRAP_CITIES`, but only `enable`
switches a city on afterwards. The next hourly tick then loads it.

To drop one, switch it off:

```bash
railway ssh --service api -- python -m safety.etl.run enable --city sea --off
```

That stops every future pull and rollup for it. There is no one-command city
delete: the data it already has stays in the database, and `/api/v1/cities`
keeps listing a city for as long as it has a `gold.city_snapshot` row, so it
stays on the map, frozen, until the rolling year ages it out.

## Everyday tasks

| Task | Command |
|---|---|
| The site's address | `railway domain --service api` |
| Watch the data load | `railway logs --service etl` |
| Site logs | `railway logs --service api` |
| Run a data tick now | `railway restart --service etl --yes` |
| City status and freshness | `railway ssh --service api -- python -m safety.etl.run status` |
| Job history | `railway ssh --service api -- python -m safety.etl.run log --since 7d` |
| Update after a code change | `deploy/railway/up.sh` (same cities; rebuilds every service) |

Restarting `etl` mid-load is safe: it stops the running step cleanly and the
next tick picks up from whatever the data says is still missing.

## Taking it down

Deletes the project, every service, both volumes and all the data. Billing
stops with it, and Railway cannot undo it.

```bash
railway delete --project "$(cat deploy/railway/.project-id)"
rm deploy/railway/.project-id
```

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `unset RAILWAY_TOKEN: a project token cannot create projects` | A project token is in the environment. Clear it (`unset RAILWAY_TOKEN`, or `Remove-Item Env:RAILWAY_TOKEN`) and use `railway login` |
| `not logged in to Railway` | `railway login`, or export `RAILWAY_API_TOKEN` |
| `jq is not installed` | Not part of Git for Windows; `winget install jqlang.jq` and open a new terminal |
| `unknown city 'xyz'` | Only the six ids in the table above exist |
| `railway init failed` with a quota or payment error | The account needs a payment method, or more plan headroom |
| `api` restarts in a loop, logs `database not ready` for more than ~20 min | `db` failed to start. `railway logs --service db`; a volume that was created but never initialised has to be deleted with its service and redeployed |
| The map draws but is empty, `/api/v1/health` reports 0 incidents | Normal before the first load finishes. `railway logs --service etl` shows how far it is |
| Drive, walk and bike directions say unavailable | Deployed with `--no-routing`, or the `valhalla` build failed. Rerun without the flag and check `railway logs --service valhalla` |
| A city stays disabled after a rerun | The bootstrap marker; run the `enable` command under "Adding or removing a city" |
| `no valhalla-tiles-* release found` | The tile release expired or was never built. Run the `valhalla-tiles` GitHub workflow, or deploy with `--no-routing` |

## What is not verified

The scripts here are a Railway deployment path restored from this repository's
history (`CLAUDE.md`, section 6) and adapted to the pruned tree; the pieces
that are new or changed have **not** been run against a live Railway project:

- City selection, the `--months` flag, argument validation and the variables
  the script builds were exercised locally against a stand-in CLI.
- `deploy/railway/fetch-tiles.sh` replaces a tile-download script that the
  prune removed. Its release lookup, both asset URLs and the checksum file were
  checked against the live GitHub release (`valhalla-tiles-20261206`); the
  1.1 GB download and the `valhalla` image build were not run.
- No `railway` command or GraphQL call in `up.sh` was executed against Railway
  in this round. They were verified against Railway CLI 5.74.0 and the live
  GraphQL schema when the script was first written, and are unchanged here
  except for the removal of its GitHub-source mode.
