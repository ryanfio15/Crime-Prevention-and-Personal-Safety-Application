"""Runtime configuration, read from the environment / .env."""

from __future__ import annotations

from pathlib import Path

from psycopg.conninfo import make_conninfo
from pydantic_settings import BaseSettings, SettingsConfigDict

REPO_ROOT = Path(__file__).resolve().parent.parent
MIGRATIONS_DIR = REPO_ROOT / "db" / "migrations"
CROSSWALK_DIR = REPO_ROOT / "reference" / "crosswalk"
SEVERITY_DIR = REPO_ROOT / "reference" / "severity"
WEB_DIR = REPO_ROOT / "web"


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=REPO_ROOT / ".env",
        env_file_encoding="utf-8",
        extra="ignore",
    )

    postgres_db: str = "safety"
    postgres_user: str = "safety"
    # No default (F20): a well-known password in code ends up in a deployment
    # sooner or later. Required in the instance .env; `dsn` refuses to build
    # without it, at connect time, so imports and DB-free tests still work.
    postgres_password: str = ""
    # Literal IPv4, not "localhost". docker-compose.yml publishes the database
    # on 127.0.0.1 only, which is an IPv4 listener, while "localhost" resolves
    # to ::1 first on Windows and on most Linux distributions. A single
    # psycopg.connect() falls back to the IPv4 address on its own, but the
    # pool's background worker does not reliably, and the failure looks like
    # `PoolTimeout: pool initialization incomplete` rather than a refused
    # connection -- a slow thing to debug from that message alone.
    postgres_host: str = "127.0.0.1"
    postgres_port: int = 55432

    # Local stand-in for the S3-compatible bronze bucket (design doc S9.2).
    bronze_root: Path = REPO_ROOT / "data" / "bronze"

    # How many days of incidents each city keeps (safety/etl/retention.py).
    # Anything older -- 366 days or more before the city's local today -- is
    # deleted from silver and never loaded again, and raw bronze pulls older
    # than this are removed from disk. The product serves exactly one rolling
    # year; nothing reads further back.
    retention_days: int = 365

    # Trailing window the backfill asks the source for, in months. The fetch is
    # clamped to the retention cutoff anyway, so twelve is enough to cover it.
    backfill_months: int = 12

    # Swagger UI / ReDoc / openapi.json. On by default: the frontend is served
    # from the same origin and names every endpoint in plain JavaScript
    # (web/app.js), so switching this off buys almost no obscurity -- it is a
    # kill switch for when the interactive docs themselves are the problem
    # (bot traffic, or not wanting the API shape clickable), not a security
    # control. Rate limiting is what protects the expensive endpoints.
    enable_docs: bool = True

    # Per-client request limiting (safety/api/ratelimit.py). On by default,
    # because the API has no authentication and /api/v1/cells builds the whole
    # city layer per uncached request. Turning it off is reasonable for local
    # development and for load testing your own instance; on anything publicly
    # reachable it is the control doing the real work.
    enable_rate_limit: bool = True

    # Serving-layer cache bounds (safety/api/main.py), the Redis stand-in from
    # S9.5. Settings rather than constants because the right size depends on how
    # many cities are enabled and how large the largest one is, which is
    # deployment configuration, not a property of the code.
    #
    # A count alone is not a bound on memory: one whole-city layer at resolution
    # 10 is ~14 MB of JSON for Philadelphia and several times that for Los
    # Angeles. The byte budget is what actually protects the container; the
    # entry count just stops a long tail of small layers accumulating. /cells
    # layers are stored gzip-compressed (about ten to one), so the budget is
    # counted in compressed bytes for them.
    cache_max_entries: int = 192
    cache_max_bytes: int = 256 * 1024 * 1024

    # Bounds on the API's database work (safety/api/main.py). The largest
    # legitimate uncached query measured on dev is ~4 s (resolution-10 cells for
    # Chicago and Los Angeles); nginx gives up at 60 s. A query past the
    # statement timeout is cancelled and answered 503, as is a request that
    # waits longer than the pool timeout for a free connection -- before, pool
    # exhaustion hung every endpoint, /health included, for 30 s and then 500ed.
    # API pool only: the ETL and migrate (safety/db.py) legitimately run for
    # minutes and never get a statement timeout.
    api_statement_timeout_ms: int = 15000
    api_pool_timeout_seconds: float = 10.0
    # Connections per API process. Eight suits the single home-server process;
    # under Kubernetes the total is replicas x this, which has to stay under the
    # cluster's max_connections with room for the ETL (docs/KUBERNETES.md).
    api_pool_max_size: int = 8

    # How long a city's refresh stamp is trusted before cached() asks the
    # database again. 0 (the default) checks on every cached lookup, as the
    # single home-server process always has. With many replicas behind a load
    # balancer that check is the one database query a cache hit still costs, so
    # Kubernetes sets a few seconds: a new ETL snapshot then reaches the map at
    # most that much later, and a cache hit touches the database not at all.
    cache_stamp_ttl_seconds: float = 0.0

    # Warm the response cache when a process starts (safety/api/main.py
    # _warm_cache): /api/v1/cities and each city's default /cells layer, fetched
    # over loopback in the background so a freshly scheduled replica does not
    # hand its first visitors a cold multi-second layer build. Off by default;
    # the Kubernetes ConfigMap turns it on.
    cache_warm_on_start: bool = False

    # Strict-Transport-Security max-age (safety/api/security.py), sent only on
    # https. One day to start (user decision 2026-10-07): long enough to matter,
    # short enough that a certificate problem does not lock browsers out for
    # long. Raise it once the headers have been stable for a while.
    hsts_max_age_seconds: int = 86400

    # HTTP behaviour for source adapters.
    http_timeout_seconds: float = 120.0
    http_max_retries: int = 4
    # Philadelphia's Carto endpoint has bad patches of a few minutes in which a
    # month's query that normally succeeds comes back 400 (seen on Railway,
    # 2026-11-16: the same URL failed at 02:04 and 02:08 and succeeded unchanged
    # at 03:20). The shared four attempts over ~30 s lose a whole first load to
    # one such patch, so Carto gets more attempts with longer, capped waits
    # (philadelphia.py _get): about 2 minutes of waiting in all.
    carto_max_retries: int = 6

    # Optional Socrata application token, shared by the four Socrata sources
    # (Chicago, Seattle, Los Angeles, Austin). Not credentials -- it identifies
    # the caller so requests are counted against a per-token quota rather than a
    # shared anonymous per-IP one. Everything works without it; a 24-month
    # backfill across four cities is where the anonymous throttle starts to bite.
    # Register one at https://evergreen.data.socrata.com/signup
    socrata_app_token: str = ""

    # --- ops convergence (safety/ops.py) ---------------------------------
    #
    # Settings rather than flags so a scheduler that runs a fixed
    # `python -m safety.ops` command line can still be steered: anything an
    # operator needs to vary is reachable as an environment variable. The CLI
    # flags are the interactive equivalent and override these.
    #
    # One city instead of every enabled one.
    ops_city: str = ""
    # Re-run a step the ledger says was attempted recently. The escape hatch for
    # "I know it failed, the portal is back up now, go".
    ops_force: bool = False
    # Print the plan and exit without doing any of it.
    ops_dry_run: bool = False
    # How long a failed step is left alone before it is retried. This exists
    # because the ops service redeploys on every push to `main`: without a
    # cooldown, a city whose portal is down gets a fresh 24-month backfill
    # attempt on every unrelated code change. Six hours is below the ETL's own
    # six-hourly tick, so a genuine outage is still retried promptly.
    ops_retry_cooldown_hours: float = 6.0

    # Bound on a single connection attempt. Without it libpq waits out the OS
    # TCP timeout, which only matters when a host accepts the packets and never
    # answers -- a wrong hostname on a platform network, say, rather than one
    # that refuses outright. wait_for_db() reads as a 60-second ceiling (30
    # attempts, 2s apart), but with an unbounded connect each attempt can cost
    # minutes: a misconfigured deployment took 66 minutes to fail, printing one
    # line. Ten seconds keeps a genuinely slow start working while making a dead
    # address fail in minutes with visible progress.
    connect_timeout_seconds: int = 10

    # How long `python -m safety.migrate` waits for another migrate to finish
    # before giving up (safety/migrate.py migration_lock, F16). Deploys are
    # serialised anyway; this bounds a manual run racing one.
    migrate_lock_wait_seconds: float = 600.0

    # Records withdrawn upstream (safety/etl/withdrawn.py, F13; docs/DEPLOY.md
    # "Operating the data"): off | report | delete. An incremental compares its
    # revision window with silver; `report` records what is missing as a
    # `withdrawn_upstream` validation issue, `delete` also removes it behind an
    # outage guard, archiving each row. Anything else means report (with a
    # warning), so a typo can neither break the import nor enable deletion.
    # The default stays report (user decision 2026-10-07); enable deletion per
    # instance in its .env.
    withdrawn_reconcile: str = "report"
    # How long deleted rows stay in etl.withdrawn_incident for exact recovery.
    withdrawn_retention_days: int = 90

    # --- directions (safety/routing/, docs/DESIGN.md S13) -----------------
    #
    # Kill switch for address search and directions. With it off the endpoints
    # answer 503 and the page hides the Directions button; nothing else about
    # the map changes. A setting rather than a deploy because the three
    # providers below are outside our control.
    directions_enabled: bool = True
    # Self-hosted Valhalla (docker-compose.yml, `routing` profile): drive, walk
    # and bike. Loopback only; the tiles are installed by
    # deploy/valhalla/fetch.sh. Down or not yet started, those three modes
    # report unavailable and transit and the map carry on.
    valhalla_url: str = "http://127.0.0.1:58002"
    # Transitous (MOTIS), a public, community-run transit planner with a
    # fair-use limit. Base URL and path are separate so a version bump of its
    # API (/api/v6/...) is a .env change, not a release.
    transitous_url: str = "https://api.transitous.org"
    transitous_plan_path: str = "/api/v6/plan"
    # Public Photon (komoot) for address search and reverse lookup.
    photon_url: str = "https://photon.komoot.io"
    # Sent in the User-Agent of every provider call, as Transitous and Photon
    # ask, so an operator who sees a problem can reach us. A URL or a mailbox.
    routing_contact: str = (
        "https://github.com/ryanfio15/Crime-Prevention-and-Personal-Safety-Application"
    )
    # Per provider call. Valhalla answers in well under a second; this bounds
    # the public services, so a slow one costs the user a clear "unavailable"
    # within seconds rather than nginx's 60 s gateway timeout.
    routing_timeout_seconds: float = 8.0
    # A forward proxy for the public providers (https:// only -- Valhalla is
    # plain http inside the deployment and is always reached directly). Empty:
    # none. The routing client never reads HTTPS_PROXY from the environment;
    # this is the one way to give it a proxy. Set from the `safety-egress`
    # ConfigMap on FABRIC sites without IPv4 (deploy/fabric/create_slice.py).
    routing_https_proxy: str = ""
    # Upstream calls allowed per UTC day, across all clients, before the mode
    # reports itself unavailable until midnight. Transitous asks for under 720
    # plans a day from us; 500 leaves room for retries and a second instance
    # (dev's .env sets 100). Photon has no stated cap; 5000 is a politeness
    # bound that the 24 h cache keeps far from reach in normal use.
    transit_daily_budget: int = 500
    geocode_daily_budget: int = 5000
    # Longest straight-line trip accepted, in km. Both ends must already be in
    # the same served city, so this is a ceiling on the cost of one request
    # (and of the walking/biking detour search), not a limit on the map: it
    # sits above every city's bbox diagonal -- lax 84.5, aus 62.7, chi 54.3,
    # phl 40.8, sea 33.3, dc 29.0 km -- so any in-city trip is accepted, while
    # a malformed or hostile request still cannot ask Valhalla or Transitous
    # for a route hundreds of km long.
    route_max_km: float = 100.0
    # Where the provider daily budgets above are counted (safety/routing/
    # budget.py): `memory`, per process, which is right for the single home-
    # server process; or `db`, one shared counter per provider per UTC day in
    # public.provider_budget (migration 023). Any deployment with more than one
    # API replica must use `db`, or the Transitous allowance is multiplied by
    # the replica count and handed back fresh on every restart.
    routing_budget_backend: str = "memory"

    # --- Kubernetes jobs (safety/joblock.py, safety/bootstrap.py) -----------
    #
    # How long an ETL pod waits for the shared Postgres advisory lock before it
    # gives up -- the in-cluster equivalent of the host units' `flock -w 21600`.
    joblock_wait_seconds: float = 21600.0
    # The cities `python -m safety.bootstrap` enables before converging, comma
    # separated. Austin's reuse terms are a deployment decision
    # (docs/DEPLOYMENT.md, "Enabling a city"); drop `aus` here to leave it off.
    bootstrap_cities: str = "phl,chi,sea,lax,dc,aus"

    # --- Cities split across databases (safety/shards.py) -------------------
    #
    # Empty (the default, and every deployment but one): one database holds
    # every city. Otherwise `host=city,city;host=city,city`, e.g.
    #   safety-db1-rw=lax,dc;safety-db2-rw=aus,phl;safety-db3-rw=chi,sea
    # -- for hardware where no single disk holds all six cities (the FABRIC
    # `sharded` profile, docs/KUBERNETES.md). Every database carries the full
    # schema; the API routes each request to its city's database, and the
    # jobs run once per database (`python -m safety.shards run -- <cmd>`).
    db_shards: str = ""
    # Set per database by `safety.shards run`, never by hand: the cities the
    # database it points at holds. The bootstrap disables every other city
    # there, so no two databases load the same one.
    shard_cities: str = ""
    # Where the ETL lock (safety/joblock.py) is taken. Empty: POSTGRES_HOST.
    # With shards it names one database for all of them, so a job on one
    # database and a job on another still never overlap -- they share one ETL
    # node's memory and the city portals' patience.
    joblock_host: str = ""

    def dsn_for(self, host: str) -> str:
        if not self.postgres_password:
            raise RuntimeError(
                "POSTGRES_PASSWORD is not set; put it in the instance .env (see .env.example)"
            )
        # Keyword/value form, NOT a postgresql:// URL. A URL requires the
        # password to be percent-encoded, and the passwords this project tells
        # you to generate routinely contain "/" and "+" (openssl rand -base64).
        # An unescaped "/" terminates the URL authority, so libpq read the
        # *username* as the host and the first half of the password as the
        # port -- surfacing as "failed to resolve host 'safety'" and
        # "Servname not supported for ai_socktype", then a PoolTimeout, with
        # nothing pointing at the password. make_conninfo quotes every value
        # itself, so no character in any of them can reshape the DSN.
        #
        # connect_timeout rides on the DSN so it applies to both plain
        # connections (safety/db.py) and the API's pool (safety/api/main.py).
        return make_conninfo(
            host=host,
            port=self.postgres_port,
            user=self.postgres_user,
            password=self.postgres_password,
            dbname=self.postgres_db,
            connect_timeout=self.connect_timeout_seconds,
        )

    @property
    def dsn(self) -> str:
        return self.dsn_for(self.postgres_host)


settings = Settings()
