# The `db` service on Railway: the same PostGIS image docker-compose.yml runs,
# plus the two things a plain image service cannot be given from outside --
# server settings, and an init script that creates the non-superuser role the
# application connects as (`safety_app`).
#
# Built by Railway from this repository (deploy/railway/up.sh sets the
# service's Dockerfile path to this file); the build context is the repo root.

FROM postgis/postgis:17-3.5

# The volume is mounted at /db, not at the image's own
# /var/lib/postgresql/data: Railway refuses a mount path under /var outright
# (`Invalid mount path`, measured 2026-12-10). deploy/railway/up.sh creates it
# at /db and this has to agree with it.
#
# And a *subdirectory* of the mount, not its root: a fresh Railway volume is
# not empty (lost+found), and initdb refuses a non-empty data directory.
ENV PGDATA=/db/pgdata \
    TZ=UTC \
    PGTZ=UTC

# Runs once, on the first start with an empty volume, after the image's own
# 10_postgis.sh has created PostGIS in POSTGRES_DB.
COPY deploy/railway/db-init.sh /docker-entrypoint-initdb.d/20-safety-app.sh

# Sized for a database of up to about 7 GB (a rolling year of all six cities;
# roughly 1.2 GB per city). Railway bills by use and lets a service grow to
# several GB of memory, so these are larger than the compose stack's.
CMD ["postgres", \
     "-c", "shared_buffers=1GB", \
     "-c", "effective_cache_size=3GB", \
     "-c", "work_mem=32MB", \
     "-c", "maintenance_work_mem=512MB", \
     "-c", "max_connections=100", \
     "-c", "max_parallel_workers_per_gather=2", \
     "-c", "max_wal_size=2GB", \
     "-c", "timezone=UTC", \
     "-c", "log_min_duration_statement=5000"]
