#!/usr/bin/env bash
# Deploy the whole site to Railway with one command, or update a deployment.
#
#   railway login                        # once per machine
#   deploy/railway/up.sh                 # create (or update) -- Philadelphia only
#   deploy/railway/up.sh phl chi sea     # the cities you want, one per argument
#   deploy/railway/up.sh --all           # all six (see the warning below)
#   deploy/railway/up.sh --no-routing    # no Valhalla: drive/walk/bike off
#   deploy/railway/up.sh --months 3      # shallower first load
#   deploy/railway/up.sh --config-only   # settings and variables, no builds
#
# Cities are plain arguments, in any order and any number from one to six:
#   phl Philadelphia   chi Chicago   sea Seattle
#   lax Los Angeles    dc  Washington DC   aus Austin
# `--city phl` and `--cities phl,chi` mean the same thing, for scripts and for
# habit. With none given the deploy loads phl alone, because a rolling year of
# all six is about 7 GB of database and a first load of several hours -- more
# than a Railway service comfortably holds. Add cities later by rerunning this
# script with the longer list; nothing is rebuilt from scratch and no data is
# dropped (railway.md, "Adding or removing a city").
#
# What it builds (railway.md):
#
#   db        PostGIS 17-3.5 (deploy/railway/db.Dockerfile), volume, private
#   api       the site and API, ONE replica, public https://*.up.railway.app
#   valhalla  street routing, tiles baked into the image (--no-routing skips it)
#   etl       always-on worker, a tick hourly (deploy/railway/etl_tick.py),
#             volume for bronze
#
# The first run creates the project and remembers its id in
# deploy/railway/.project-id (git-ignored). Every later run updates that same
# project in place: settings and variables re-applied, every service rebuilt
# from the working tree, generated passwords kept. Data is never touched.
#
# Everything goes through the Railway CLI and its login, so there is no token
# to create or paste. The CLI's own commands create the project and upload the
# code (`railway up`). What it has no command for -- start command, health
# check, restart policy, Dockerfile path, volumes, the domain -- goes through
# Railway's public GraphQL API by way of `railway api`, which is also what
# keeps reruns idempotent. Railway's config-as-code files (railway.toml) are
# deprecated, so they are not used.
#
# In CI or anywhere without a browser login, export RAILWAY_API_TOKEN (an
# account token from railway.com/account/tokens) instead; the CLI uses it.
#
# Requires: railway (CLI), curl, jq, openssl, and bash -- not sh. Nothing here
# needs bash 4, so macOS's /bin/bash (3.2) runs it; on Windows it is the
# bash.exe Git for Windows installs (`railway.md`, "How to run the script").
# Empty arrays are therefore never expanded bare under `set -u`, which 3.2
# treats as an unbound variable.

# shellcheck disable=SC2016  # GraphQL queries: the $vars are GraphQL's, not the shell's.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$here/../.." && pwd)
cd "$repo"

state_file=$here/.project-id

# Every city this deployment knows how to serve, in the order they are listed
# everywhere else (CLAUDE.md section 1). An id not in here has no adapter and
# no crosswalk, so `enable` would refuse it anyway.
ALL_CITIES=(phl chi sea lax dc aus)

name=safety-map
workspace=
routing=1
deploy=1
months=${BACKFILL_MONTHS:-12}
requested=()

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'up.sh: %s\n' "$*" >&2; exit 1; }
usage() { sed -n '2,33p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

# add_cities phl,chi  /  add_cities "phl chi"  /  add_cities phl
# Validates every id and appends it once, so a city named twice -- or named
# both as a bare argument and in a --cities list -- is not loaded twice.
add_cities() {
    local item city known dup k
    IFS=', ' read -r -a item <<< "$1"
    for city in "${item[@]}"; do
        city=$(printf '%s' "$city" | tr '[:upper:]' '[:lower:]')
        [[ -n $city ]] || continue
        known=0
        for k in "${ALL_CITIES[@]}"; do
            [[ $city == "$k" ]] && known=1
        done
        [[ $known == 1 ]] || die "unknown city '$city': pick from ${ALL_CITIES[*]}"
        dup=0
        if [[ ${#requested[@]} -gt 0 ]]; then
            for k in "${requested[@]}"; do
                [[ $city == "$k" ]] && dup=1
            done
        fi
        [[ $dup == 1 ]] || requested+=("$city")
    done
}

# An option that takes a value, with none after it: `shift 2` would fail and
# `set -e` would exit silently, which reads like a crash.
needs_value() { [[ $# -ge 2 ]] || die "$1 needs a value (try --help)"; }

while [[ $# -gt 0 ]]; do
    case $1 in
        --name) needs_value "$@"; name=$2; shift 2 ;;
        --workspace) needs_value "$@"; workspace=$2; shift 2 ;;
        --no-routing) routing=0; shift ;;
        --config-only) deploy=0; shift ;;
        --months) needs_value "$@"; months=$2; shift 2 ;;
        --all | --all-cities) add_cities "${ALL_CITIES[*]}"; shift ;;
        --city | --cities) needs_value "$@"; add_cities "$2"; shift 2 ;;
        --city=* | --cities=*) add_cities "${1#*=}"; shift ;;
        -h | --help) usage 0 ;;
        -*) die "unknown option: $1 (try --help)" ;;
        # A bare argument is a city id: `up.sh phl chi sea`.
        *) add_cities "$1"; shift ;;
    esac
done

# One city by default, not six: see the header. BOOTSTRAP_CITIES in the
# environment overrides that default, for a scripted deploy that already has
# the list in a variable.
if [[ ${#requested[@]} -eq 0 ]]; then
    add_cities "${BOOTSTRAP_CITIES:-phl}"
fi

# Canonical order, so reruns that name the same cities in a different order do
# not look like a change in the Railway variable.
cities=
for k in "${ALL_CITIES[@]}"; do
    for c in "${requested[@]}"; do
        [[ $c == "$k" ]] && cities=${cities:+$cities,}$k
    done
done

case $months in
    '' | *[!0-9]*) die "--months takes a whole number of months, not '$months'" ;;
esac

# --- preflight ---------------------------------------------------------------

for cmd in railway curl jq openssl; do
    command -v "$cmd" > /dev/null || die "$cmd is not installed$( [[ $cmd == railway ]] && printf '%s' \
        ' (npm i -g @railway/cli, or see https://docs.railway.com/cli)')"
done
# A project token (RAILWAY_TOKEN) cannot create projects or services.
[[ -z ${RAILWAY_TOKEN:-} ]] || die "unset RAILWAY_TOKEN: a project token cannot create projects; use \`railway login\` (or RAILWAY_API_TOKEN)"
who=$(railway whoami 2>&1) || die "not logged in to Railway: run \`railway login\` (or export RAILWAY_API_TOKEN), then try again"
echo "$who"
echo "cities: $cities (${months}-month first load)"

tmp_err=$(mktemp)
trap 'rm -f "$tmp_err"' EXIT

# --- GraphQL -----------------------------------------------------------------

# gql QUERY [VARIABLES_JSON] -> prints .data; dies on any error.
gql() {
    local out
    out=$(gql_try "$@") || die "Railway API: $out"
    printf '%s\n' "$out"
}

# gql_try QUERY [VARIABLES_JSON] -> prints .data, or the error text and fails.
# `railway api` prints the whole response ({"data", "errors"}) on stdout, a
# one-line summary on stderr, and exits non-zero on any error -- validation,
# resolver or authorization alike.
gql_try() {
    local resp
    if resp=$(railway api "$1" --variables "${2:-"{}"}" --compact 2> "$tmp_err"); then
        jq -c '.data' <<< "$resp"
        return 0
    fi
    if jq -e '(.errors // []) | length > 0' > /dev/null 2>&1 <<< "$resp"; then
        jq -r '[.errors[].message] | join("; ")' <<< "$resp"
    else
        printf '%s\n' "$(cat "$tmp_err")${resp:+ $resp}"
    fi
    return 1
}

project_query='query($id: String!) {
  project(id: $id) {
    id name
    environments { edges { node { id name } } }
    services { edges { node { id name } } }
  }
}'

# --- project -----------------------------------------------------------------

if [[ -s $state_file ]]; then
    project_id=$(< "$state_file")
    log "updating Railway project $project_id"
    project=$(gql "$project_query" "$(jq -nc --arg id "$project_id" '{id: $id}')")
else
    log "creating Railway project '$name'"
    init_args=(init --name "$name" --json)
    [[ -n $workspace ]] && init_args+=(--workspace "$workspace")
    init_out=$(railway "${init_args[@]}") || die "railway init failed: $init_out"
    project_id=$(jq -r '.id // .projectId // .project.id // empty' <<< "$init_out" 2> /dev/null || true)
    if [[ -z $project_id ]]; then
        project_id=$(railway status --json | jq -r '.id // .project.id // empty')
    fi
    [[ -n $project_id ]] || die "could not read the new project's id from: $init_out"
    printf '%s\n' "$project_id" > "$state_file"
    project=$(gql "$project_query" "$(jq -nc --arg id "$project_id" '{id: $id}')")
fi

env_id=$(jq -r '[.project.environments.edges[].node] | (map(select(.name == "production")) + .)[0].id' <<< "$project")
[[ -n $env_id && $env_id != null ]] || die "project $project_id has no environment"
railway link --project "$project_id" --environment "$env_id" > /dev/null

# --- services ----------------------------------------------------------------

service_id() {
    jq -r --arg n "$1" '.project.services.edges[].node | select(.name == $n) | .id' <<< "$project"
}

ensure_service() {
    local svc=$1 id
    id=$(service_id "$svc")
    if [[ -z $id ]]; then
        id=$(gql 'mutation($input: ServiceCreateInput!) { serviceCreate(input: $input) { id name } }' \
            "$(jq -nc --arg p "$project_id" --arg n "$svc" '{input: {projectId: $p, name: $n}}')" \
            | jq -r '.serviceCreate.id')
        echo "    created service $svc ($id)" >&2
    fi
    printf '%s\n' "$id"
}

# Attach a volume unless the service already has one. A volume belongs to
# exactly one service; deleting it deletes the data, so this never does.
ensure_volume() {
    local svc=$1 sid=$2 mount=$3 existing
    if existing=$(gql_try 'query($id: String!) { project(id: $id) { volumes { edges { node {
              name volumeInstances { edges { node { serviceId mountPath } } } } } } } }' \
            "$(jq -nc --arg id "$project_id" '{id: $id}')"); then
        if jq -e --arg s "$sid" '[.project.volumes.edges[].node.volumeInstances.edges[].node
                | select(.serviceId == $s)] | length > 0' > /dev/null <<< "$existing"; then
            return 0
        fi
    else
        echo "    (could not list volumes: $existing; creating one for $svc)" >&2
    fi
    gql 'mutation($input: VolumeCreateInput!) { volumeCreate(input: $input) { id name } }' \
        "$(jq -nc --arg p "$project_id" --arg e "$env_id" --arg s "$sid" --arg m "$mount" \
            '{input: {projectId: $p, environmentId: $e, serviceId: $s, mountPath: $m}}')" > /dev/null
    echo "    attached a volume to $svc at $mount" >&2
}

# set_vars SERVICE_ID JSON_OBJECT: merge, never replace, and do not deploy yet.
set_vars() {
    gql 'mutation($input: VariableCollectionUpsertInput!) { variableCollectionUpsert(input: $input) }' \
        "$(jq -nc --arg p "$project_id" --arg e "$env_id" --arg s "$1" --argjson v "$2" \
            '{input: {projectId: $p, environmentId: $e, serviceId: $s, variables: $v, skipDeploys: true}}')" \
        > /dev/null
}

get_vars() {
    gql 'query($p: String!, $e: String!, $s: String!) {
           variables(projectId: $p, environmentId: $e, serviceId: $s) }' \
        "$(jq -nc --arg p "$project_id" --arg e "$env_id" --arg s "$1" '{p: $p, e: $e, s: $s}')" \
        | jq -c '.variables // {}'
}

# configure SERVICE_ID JSON_OBJECT: the service's deploy and build settings.
configure() {
    gql 'mutation($s: String!, $e: String!, $input: ServiceInstanceUpdateInput!) {
           serviceInstanceUpdate(serviceId: $s, environmentId: $e, input: $input) }' \
        "$(jq -nc --arg s "$1" --arg e "$env_id" --argjson i "$2" '{s: $s, e: $e, input: $i}')" > /dev/null
}

log "services"
db_id=$(ensure_service db)
api_id=$(ensure_service api)
etl_id=$(ensure_service etl)
valhalla_id=
if [[ $routing == 1 ]]; then
    valhalla_id=$(ensure_service valhalla)
fi

# /db, not the image's own /var/lib/postgresql/data: Railway rejects a mount
# path anywhere under /var with `BAD_USER_INPUT: Invalid mount path` (measured
# 2026-12-10 against the live API -- /var/lib/postgresql/data, /var/lib/postgresql
# and /var/lib are all refused; /data and /db are accepted). db.Dockerfile
# therefore sets PGDATA=/db/pgdata. Change the two together, and never change
# them on a deployment that already has data: Postgres would initdb an empty
# directory and the old one would just sit there unused.
ensure_volume db "$db_id" /db
ensure_volume etl "$etl_id" /data

# --- variables ---------------------------------------------------------------

log "variables"

# Passwords are generated once and then kept: the database volume remembers the
# first ones, so a new value on a rerun would lock the app out (the PostGIS
# image honours POSTGRES_PASSWORD only at initdb, on an empty volume). Hex
# only -- not base64 -- so nothing in a password can be mistaken for syntax by
# a tool along the way.
db_vars=$(get_vars "$db_id")
superuser_pw=$(jq -r '.POSTGRES_PASSWORD // empty' <<< "$db_vars")
app_pw=$(jq -r '.SAFETY_APP_PASSWORD // empty' <<< "$db_vars")
[[ -n $superuser_pw ]] || superuser_pw=$(openssl rand -hex 24)
[[ -n $app_pw ]] || app_pw=$(openssl rand -hex 24)

# RAILWAY_DOCKERFILE_PATH as well as the dockerfilePath setting below: Railway
# reads the variable at build time, so keeping the two equal means a service
# redeployed from the dashboard builds the same image as one deployed here.
set_vars "$db_id" "$(jq -nc --arg su "$superuser_pw" --arg app "$app_pw" '{
    POSTGRES_USER: "postgres", POSTGRES_PASSWORD: $su, POSTGRES_DB: "safety",
    SAFETY_APP_PASSWORD: $app, RAILWAY_DOCKERFILE_PATH: "deploy/railway/db.Dockerfile" }')"

# Settings both app services read (safety/config.py). ${{...}} are Railway
# references, resolved by Railway at deploy time.
common=$(jq -nc --arg cities "$cities" --arg months "$months" \
    --arg socrata "${SOCRATA_APP_TOKEN:-}" --arg routing "$routing" '{
    POSTGRES_HOST: "${{db.RAILWAY_PRIVATE_DOMAIN}}",
    POSTGRES_PORT: "5432",
    POSTGRES_DB: "safety",
    POSTGRES_USER: "safety_app",
    POSTGRES_PASSWORD: "${{db.SAFETY_APP_PASSWORD}}",
    RETENTION_DAYS: "365",
    BACKFILL_MONTHS: $months,
    BOOTSTRAP_CITIES: $cities,
    DIRECTIONS_ENABLED: "true",
    ROUTING_BUDGET_BACKEND: "db",
    TRANSIT_DAILY_BUDGET: "100",
    GEOCODE_DAILY_BUDGET: "2000",
    ROUTING_TIMEOUT_SECONDS: "8"
  }
  + (if $routing == "1" then {VALHALLA_URL: "http://${{valhalla.RAILWAY_PRIVATE_DOMAIN}}:8002"} else {} end)
  + (if $socrata != "" then {SOCRATA_APP_TOKEN: $socrata} else {} end)')

set_vars "$api_id" "$(jq -c '. + {
    RAILWAY_DOCKERFILE_PATH: "Dockerfile",
    PORT: "8080",
    ENABLE_DOCS: "true",
    ENABLE_RATE_LIMIT: "true",
    CACHE_MAX_ENTRIES: "192",
    CACHE_MAX_BYTES: "268435456",
    CACHE_STAMP_TTL_SECONDS: "5",
    CACHE_WARM_ON_START: "true",
    API_POOL_MAX_SIZE: "8",
    API_STATEMENT_TIMEOUT_MS: "15000",
    API_POOL_TIMEOUT_SECONDS: "10",
    HSTS_MAX_AGE_SECONDS: "86400"
  }' <<< "$common")"

# SHARD_CITIES is what makes a city *subset* hold. Migration 006 seeds the
# registry with phl enabled, so on a deployment of, say, chi alone, the first
# tick would otherwise find phl switched on and load a year of it too.
# safety/bootstrap.py reads SHARD_CITIES and switches off every enabled city
# that is not in it -- the only thing in the codebase that reads it, and
# harmless with one database (DB_SHARDS is unset, so safety/shards.py is never
# involved). Set to the same list as BOOTSTRAP_CITIES, so what the deploy asked
# for is exactly what the database ends up loading.
set_vars "$etl_id" "$(jq -c --arg cities "$cities" '. + {
    RAILWAY_DOCKERFILE_PATH: "Dockerfile",
    BRONZE_ROOT: "/data/bronze",
    SHARD_CITIES: $cities,
    WITHDRAWN_RECONCILE: "report",
    OPS_RETRY_COOLDOWN_HOURS: "6",
    JOBLOCK_WAIT_SECONDS: "600"
  }' <<< "$common")"

if [[ $routing == 1 ]]; then
    # The newest tiles release, so a rerun after the monthly tiles build picks
    # it up (and busts the image's build cache). `latest` if GitHub is
    # unreachable. The tiles cover all six cities whatever this deploy loads --
    # they are built from .github/workflows/valhalla-tiles.yml, not from here.
    tiles_repo=${VALHALLA_TILES_REPO:-ryanfio15/Crime-Prevention-and-Personal-Safety-Application}
    tiles_tag=$(curl -fsS "https://api.github.com/repos/$tiles_repo/releases?per_page=30" 2> /dev/null | jq -r '
        [.[] | select((.tag_name | startswith("valhalla-tiles-")) and (.draft | not)
                      and (.prerelease | not) and .author.login == "github-actions[bot]")]
        | sort_by(.published_at) | last | .tag_name // empty' 2> /dev/null || true)
    tiles_tag=${tiles_tag:-latest}
    echo "    routing tiles: $tiles_tag"
    set_vars "$valhalla_id" "$(jq -nc --arg t "$tiles_tag" --arg r "$tiles_repo" '{
        VALHALLA_TILES_TAG: $t, VALHALLA_TILES_REPO: $r,
        RAILWAY_DOCKERFILE_PATH: "deploy/railway/valhalla.Dockerfile" }')"
fi

# --- service settings --------------------------------------------------------

log "service settings"

configure "$db_id" '{
  "dockerfilePath": "deploy/railway/db.Dockerfile",
  "restartPolicyType": "ALWAYS",
  "numReplicas": 1
}'

# One replica, by design. The health check runs a query through the pool; its
# long timeout covers a first deploy waiting out the database's initdb.
configure "$api_id" '{
  "dockerfilePath": "Dockerfile",
  "startCommand": "/usr/local/bin/docker-entrypoint.sh sh deploy/railway/start-api.sh",
  "healthcheckPath": "/api/v1/health",
  "healthcheckTimeout": 1500,
  "restartPolicyType": "ALWAYS",
  "numReplicas": 1
}'

# An always-on worker that schedules its own hourly ticks (etl_tick.py --loop),
# not a Railway cron job: the schedule then lives in this repository, next to
# the steps it runs. A null cronSchedule clears one set by hand.
configure "$etl_id" '{
  "dockerfilePath": "Dockerfile",
  "startCommand": "/usr/local/bin/docker-entrypoint.sh python deploy/railway/etl_tick.py --loop",
  "cronSchedule": null,
  "restartPolicyType": "ALWAYS",
  "numReplicas": 1
}'

if [[ $routing == 1 ]]; then
    configure "$valhalla_id" '{
      "dockerfilePath": "deploy/railway/valhalla.Dockerfile",
      "restartPolicyType": "ALWAYS",
      "numReplicas": 1
    }'
fi

# --- public URL --------------------------------------------------------------

# The api service's public hostname, created if it has none. Railway generates
# a *.up.railway.app name on request; targetPort has to be the port the app
# listens on (PORT=8080, set above), because a service with no deployment yet
# has nothing for Railway to infer it from.
#
# Asked for BEFORE the builds, not after, so the address is on screen even if a
# build then fails -- and so the site is reachable the moment the api service
# passes its health check. Creating it is idempotent: an existing domain is
# returned rather than duplicated, which is what makes a rerun safe.
ensure_domain() {
    local existing created
    existing=$(gql_try 'query($p: String!, $e: String!, $s: String!) {
                 domains(projectId: $p, environmentId: $e, serviceId: $s) { serviceDomains { domain } } }' \
        "$(jq -nc --arg p "$project_id" --arg e "$env_id" --arg s "$api_id" '{p: $p, e: $e, s: $s}')" \
        | jq -r '.domains.serviceDomains[0].domain // empty' 2> /dev/null || true)
    if [[ -n $existing ]]; then
        printf '%s\n' "$existing"
        return 0
    fi
    created=$(gql_try 'mutation($input: ServiceDomainCreateInput!) { serviceDomainCreate(input: $input) { domain } }' \
        "$(jq -nc --arg e "$env_id" --arg s "$api_id" '{input: {environmentId: $e, serviceId: $s, targetPort: 8080}}')" \
        | jq -r '.serviceDomainCreate.domain // empty' 2> /dev/null || true)
    printf '%s\n' "$created"
}

log "public URL"
domain=$(ensure_domain)
if [[ -n $domain ]]; then
    echo "    https://$domain"
else
    # Not fatal: the builds are worth starting anyway, and the domain is tried
    # again once they are done.
    echo "    could not get a domain yet; trying again after the builds" >&2
fi

# --- deploy ------------------------------------------------------------------

# deploy_service NAME WHAT: upload the working tree and build that service.
# `--ci` so it streams the build and returns when the build is handed over,
# instead of taking over the terminal.
deploy_service() {
    log "building and deploying $1 ($2)"
    railway up --service "$1" --ci
}

if [[ $deploy == 1 ]]; then
    # The database first: the API waits for it, but a database still building
    # when the API starts only makes the first deploy's logs harder to read.
    deploy_service db "the first start runs initdb: several minutes"
    if [[ $routing == 1 ]]; then
        deploy_service valhalla "downloads ~1.1 GB of tiles into the image"
    fi
    deploy_service api "one replica"
    # Its first tick starts as soon as it is up: on a new project that enables
    # the cities and begins the load.
    deploy_service etl "worker, a tick now and then hourly at :20"
fi

# --- what you got ------------------------------------------------------------

# One more try, for the case where the domain could not be created before the
# builds (a brand-new service Railway was not ready to name yet).
if [[ -z $domain ]]; then
    domain=$(ensure_domain)
fi

cat << EOF

Done.

  Project:  https://railway.com/project/$project_id
  Cities:   $cities

The first load takes about an hour per city, mostly waiting on the city
portals. The site shows a progress bar meanwhile, and each city appears on the
map as soon as its own load finishes.

  Data job logs:   railway logs --service etl
  Site logs:       railway logs --service api
  Run a tick now:  railway restart --service etl --yes
  City status:     railway ssh --service api -- python -m safety.etl.run status
  Take it down:    railway delete --project $project_id --yes
EOF

# The address last, on its own, because it is the one line anybody actually
# wants off this screen -- and the last line is what survives a terminal full
# of build output. The api service answers as soon as its health check passes,
# which is a minute or two after its build, so a click straight away may still
# be waiting on the deployment.
if [[ -n $domain ]]; then
    cat << EOF

  Open the site:  https://$domain

EOF
else
    cat << 'EOF'

  No public domain yet. Generate one with:
      railway domain --service api --port 8080

EOF
fi
