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

Everything below is the long version of those two lines. It works the same on
**macOS**, **Linux** and **Windows**; only the install step and how you invoke
the script differ, and both are spelled out per platform.

---

## 1. Install what it needs

Four things: `git`, the Railway CLI, `jq`, and a bash shell. `curl` and
`openssl` are also used and are already present on all three platforms.

### macOS

```bash
# Homebrew itself, if you do not have it: https://brew.sh
brew install git jq
brew install railway                    # the Railway CLI
```

No Node needed with Homebrew. If you would rather not use Homebrew, either of
these also works:

```bash
bash <(curl -fsSL railway.com/install.sh)   # installs the CLI into ~/.railway/bin
npm i -g @railway/cli                       # needs Node 16+
```

macOS ships a bash shell at `/bin/bash`, so the deploy script runs as-is. It
is bash **3.2**, which is ancient but sufficient — the script is written not to
need anything newer. `curl` and `openssl` (LibreSSL) are built in.

### Linux

```bash
# Debian / Ubuntu
sudo apt update && sudo apt install -y git jq curl

# Fedora / RHEL
sudo dnf install -y git jq curl

# Arch
sudo pacman -S git jq curl
```

Then the CLI, whichever you prefer:

```bash
bash <(curl -fsSL railway.com/install.sh)   # installs into ~/.railway/bin
npm i -g @railway/cli                       # needs Node 16+
brew install railway                        # if you use Homebrew on Linux
```

If you install with the script, make sure `~/.railway/bin` is on your `PATH`.

### Windows

Install each of these from PowerShell, then **close the window and open a new
one** — installers change `PATH`, and a window that was already open does not
see it. A "not recognized as the name of a cmdlet" error right after installing
is almost always this.

```powershell
winget install Git.Git                  # git, and the bash.exe that runs the script
winget install jqlang.jq                # jq is NOT part of Git for Windows
winget install OpenJS.NodeJS.LTS        # Node, which the CLI installs through
npm install -g @railway/cli             # the Railway CLI
```

`scoop install railway` works instead of the npm route if you use Scoop.
`curl` and `openssl` come with Git for Windows.

> **If npm refuses to run the CLI's install script**, with
> `1 package has install scripts not yet covered by allowScripts`, that
> postinstall step is what downloads the actual `railway.exe` — allow it and
> reinstall:
>
> ```powershell
> npm config set allow-scripts=@railway/cli --location=user
> npm install -g @railway/cli
> ```
>
> Then check it worked with `railway --version`.

### Check it, on any platform

```bash
git --version
railway --version        # tested with 5.74.0 and 5.80.2
jq --version
```

Three version numbers and you are ready. Then get the code:

```bash
git clone https://github.com/ryanfio15/Crime-Prevention-and-Personal-Safety-Application.git
cd Crime-Prevention-and-Personal-Safety-Application
```

Run every command below from that directory. `railway logs` and friends need
the project link that `up.sh` leaves there.

## 2. How to run the script, per platform

The deploy is a bash script. On macOS and Linux that is nothing to think about.

**macOS and Linux** — run it directly:

```bash
deploy/railway/up.sh phl chi
```

**Windows** — PowerShell cannot run a `.sh` itself, so hand it to the
`bash.exe` that Git for Windows installs:

```powershell
$bash = "C:\Program Files\Git\bin\bash.exe"
Test-Path $bash                              # must print True
& $bash deploy/railway/up.sh phl chi
```

`&` is PowerShell's "run this program" operator, and everything after
`& $bash <script>` is passed through untouched — all the options below work
unchanged. Any variable you set with `$env:` reaches the script too. `$bash`
lasts only for that window; set it again in a new one. In a **Git Bash** window
(right-click the repo folder → *Open Git Bash here*) drop the `& $bash` prefix
and use the macOS/Linux form.

Nothing here needs WSL or a Linux VM. If `railway` is not found from inside Git
Bash, add `%APPDATA%\npm` to your `PATH`, or run `railway login` from
PowerShell — the login is stored per user, so the script finds it either way.

Two things that do not work anywhere:

- `sh deploy/railway/up.sh` — it is a bash script (arrays, `[[ ]]`) and fails
  under plain `sh`. Run the file, or call `bash` explicitly.
- Running it from inside `deploy/railway/`. The script finds the repository
  root itself, but the Railway project link it leaves behind belongs in the
  directory you run it from.

## 3. Log in

```bash
railway login                # opens a browser
railway login --browserless  # a server or SSH session with no browser
railway whoami               # check it is the account that should own the project
```

That login is the whole credential — there is no token to create or paste. Two
exceptions:

- **CI, or no browser at all:** export `RAILWAY_API_TOKEN`, an *account* token
  from [railway.com/account/tokens](https://railway.com/account/tokens).
- **`RAILWAY_TOKEN` already set** (from a Railway CI snippet): unset it. It is a
  *project* token and cannot create projects or services, so `up.sh` stops
  before it changes anything and tells you to clear it. `unset RAILWAY_TOKEN`
  on macOS and Linux; `Remove-Item Env:RAILWAY_TOKEN` in PowerShell.

The account needs a payment method: the database and the API are always on.

## 4. Deploy

```bash
export SOCRATA_APP_TOKEN=...            # optional, faster first load; skip if you have none
deploy/railway/up.sh phl chi
```

In PowerShell that first line is `$env:SOCRATA_APP_TOKEN = "..."`.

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
project, services, variables, service settings, **public URL**, then a build
per service. It finishes with `Done.`, a summary, and the site's address as the
very last line:

```
  Open the site:  https://safety-map-production-1a2b.up.railway.app
```

**You do not have to create a domain yourself.** The script asks Railway to
generate the `*.up.railway.app` address for the `api` service, and does it
*before* the builds, so the address is on screen even if a build fails and the
site is reachable the moment `api` passes its health check. On a rerun the
existing domain is reused, never duplicated. Clicking it in the first minute or
two may still show Railway's "deployment in progress" page; that is the health
check, not a failure.

**If the script stops before `Done.`, nothing further runs on its own** — fix
what it printed and run the same command again. A rerun picks up the same
project and skips whatever already exists, so an interrupted deploy is safe to
resume.

It creates four services, two volumes and one domain:

| Service | Built from | Volume | Public |
|---|---|---|---|
| `db` | `deploy/railway/db.Dockerfile` — PostGIS 17-3.5, app role `safety_app` | `/db` (`PGDATA=/db/pgdata`) | no |
| `api` | `Dockerfile` — waits for the database, migrates, serves the site and API | — | **yes** |
| `valhalla` | `deploy/railway/valhalla.Dockerfile` — routing, tiles in the image | — | no |
| `etl` | `Dockerfile` — `etl_tick.py --loop`, a tick at start then hourly at :20 UTC | `/data` (bronze snapshots) | no |

## 5. Watch it come up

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

## 6. Check the site

The address is the last line `up.sh` printed. If you have lost it:

```bash
railway domain --service api                  # prints the existing one
curl https://<address>/api/v1/health          # status: ok
curl https://<address>/api/v1/cities          # one entry per city, once loaded
```

In PowerShell use `Invoke-RestMethod`, not `curl` — PowerShell's `curl` is a
different command that does not take these flags.

The map loads straight away and shows a progress bar; there is no data yet.

## 7. Check the right cities are loading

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
railway delete --project "$(cat deploy/railway/.project-id)" --yes
rm deploy/railway/.project-id
```

In PowerShell: `railway delete --project (Get-Content deploy/railway/.project-id) --yes`.
Add `--2fa-code 123456` if your account has two-factor authentication.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `unset RAILWAY_TOKEN: a project token cannot create projects` | A project token is in the environment. Clear it and use `railway login` |
| `not logged in to Railway` | `railway login`, or export `RAILWAY_API_TOKEN` |
| `jq is not installed` | Not part of Git for Windows and not preinstalled on macOS; see step 1 |
| `railway: command not found` in Git Bash, but it works in PowerShell | `%APPDATA%\npm` is not on `PATH`. Add it, or just run `railway login` from PowerShell |
| `railway: command not found` after the install script on macOS/Linux | `~/.railway/bin` is not on `PATH` |
| npm says `install scripts not yet covered by allowScripts` | The CLI's postinstall is what downloads the binary; see the note in step 1 |
| `unknown city 'xyz'` | Only the six ids in the table above exist |
| `--months needs a value` | An option was given with nothing after it |
| `Railway API: Invalid mount path` | Railway refuses a volume mount path under `/var` (and other system directories). The database volume is at `/db` with `PGDATA=/db/pgdata` for exactly that reason — if you move one, move both. Rerun after fixing; services already created are reused |
| `railway init failed` with a quota or payment error | The account needs a payment method, or more plan headroom |
| `api` restarts in a loop, logging `database not ready` for more than ~20 min | `db` failed to start. `railway logs --service db`; a volume created but never initialised has to be deleted with its service and redeployed |
| The map draws but is empty, `/api/v1/health` reports 0 incidents | Normal before the first load finishes. `railway logs --service etl` shows how far it is |
| Drive, walk and bike directions say unavailable | Deployed with `--no-routing`, or the `valhalla` build failed. Rerun without the flag and check `railway logs --service valhalla` |
| A city stays disabled after a rerun | The bootstrap marker; run the `enable` command under "Adding or removing a city" |
| `no valhalla-tiles-* release found` | The tile release expired or was never built. Run the `valhalla-tiles` GitHub workflow, or deploy with `--no-routing` |

## What is not verified

The scripts here are a Railway deployment path restored from this repository's
history (`CLAUDE.md`, section 6) and adapted to the pruned tree. What has and
has not been exercised:

**A full deployment was run and came up** — 2026-12-10, CLI 5.80.2,
`up.sh phl chi`. All four services deployed, the `valhalla` image built with
the real 1.1 GB tile download (`valhalla-tiles-20261206`, checksums verified),
the generated domain served, and roughly 25 minutes after the worker started:

| Check | Result |
|---|---|
| `/api/v1/health` | 200 in 0.29 s, 378,353 incidents |
| `GET /` | 200, 27,613 B |
| `/api/v1/cities` | `chi` 226,493 and `phl` 151,860, a full year each — and no other city loading |
| `/api/v1/cells?city=phl&resolution=8` | 200, 475,870 B in 0.32 s |
| `/api/v1/directions/status` | all four modes available |
| `POST /api/v1/directions` (walk) | 3 routes, each with its safety `activity` block |
| `POST /api/v1/geocode` | "City Hall, Philadelphia" resolved |

So the database volume initialises at `/db/pgdata`, the 24 migrations apply,
the domain works, routing answers from the baked-in tiles, and the city subset
holds. "About an hour per city" above is conservative — two cities took well
under that.

What is still open:

- **Not verified on macOS or Linux.** Every command in this document was run on
  Windows. The script avoids bash 4 features so macOS's bash 3.2 can run it,
  and the two places that would have broken there are fixed, but no Mac or
  Linux machine has run it.
- **Not yet observed on a live deployment:** the retention prune, the daily
  time-of-day rebuild, and a second day's incremental tick. Those are hours and
  a day out from a first load.
- **Do not edit `up.sh` while it is running.** Bash reads a script
  incrementally, so an edit mid-run makes it resume inside whatever text moved,
  and it dies with something like `line 441: not: command not found`. The
  builds already handed to Railway are unaffected; rerun the script, or
  `--config-only` if the builds were done.
