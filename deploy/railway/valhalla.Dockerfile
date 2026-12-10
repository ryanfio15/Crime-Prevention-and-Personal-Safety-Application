# The `valhalla` service on Railway: street routing for the drive, walk and
# bike directions, with the tiles baked into the image at build time.
#
# docker-compose.yml mounts the tiles from a host directory that
# deploy/valhalla/fetch.sh fills and swaps. Railway has neither a host
# directory nor an init container, and a volume would tie the service to one
# replica for no benefit, so the same verified download runs in a build stage
# instead (deploy/railway/fetch-tiles.sh) and the server image starts serving
# immediately. A new month's tiles = a rebuild: deploy/railway/up.sh resolves
# the newest release and passes its tag in VALHALLA_TILES_TAG, which also
# breaks the build cache exactly when the tiles change.
#
# The tiles always cover all six cities -- they are built from
# deploy/valhalla/regions.tsv, not from the city list a deploy chose. Routing
# through a city whose data is not loaded works; the route simply carries no
# activity annotation for the cells it crosses.
#
# Build context: the repo root.

FROM debian:bookworm-slim AS tiles
# Railway passes a service's variables to the build as ARGs; up.sh sets both of
# these on the valhalla service. The defaults make a bare
# `docker build -f deploy/railway/valhalla.Dockerfile .` work too.
ARG VALHALLA_TILES_TAG=latest
ARG VALHALLA_TILES_REPO=ryanfio15/Crime-Prevention-and-Personal-Safety-Application
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl jq \
    && rm -rf /var/lib/apt/lists/*
COPY deploy/railway/fetch-tiles.sh /fetch-tiles.sh
RUN chmod +x /fetch-tiles.sh \
    && VALHALLA_TILES_REPO="$VALHALLA_TILES_REPO" /fetch-tiles.sh /data "$VALHALLA_TILES_TAG" \
    && chmod -R a+rX /data

# Pinned by digest, as in docker-compose.yml: the tiles are built by this same
# digest (deploy/valhalla/build.sh). Change them together -- a tile format
# change between builder and server shows up only as failed routes.
FROM ghcr.io/valhalla/valhalla:3.9.1@sha256:4fd114eb1d26b8fc2f43bcb3df234c1b63a0bf13c277405e5943d5361dc575de
COPY --from=tiles /data /data
# nobody:nogroup, as in docker-compose.yml; it only reads /data and keeps its
# ZeroMQ IPC sockets in /tmp.
USER 65534:65534
EXPOSE 8002
# The config travels with the tiles and names /data/valhalla_tiles.tar; "2" is
# the worker thread count.
CMD ["valhalla_service", "/data/valhalla.json", "2"]
