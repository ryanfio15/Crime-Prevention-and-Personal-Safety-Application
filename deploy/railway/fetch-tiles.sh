#!/usr/bin/env bash
# Download one Valhalla tile release into a directory, checksum-verified.
#
#   deploy/railway/fetch-tiles.sh <dest-dir> [tag]
#
# Runs in a Docker build stage (deploy/railway/valhalla.Dockerfile), where
# there is no symlink to swap, no running container to restart and no rollback
# to keep -- which is everything deploy/valhalla/fetch.sh does beyond the
# download, and why that script is not reusable here. It needs curl, jq and
# sha256sum and nothing else.
#
# The tiles are built elsewhere: .github/workflows/valhalla-tiles.yml runs
# deploy/valhalla/build.sh monthly and publishes a release tagged
# valhalla-tiles-YYYYMMDD with three assets -- valhalla_tiles.tar (~1.1 GB),
# valhalla.json (the config, which names the tar) and SHA256SUMS. A build peaks
# at ~4 GB RAM and ~6.5 GB disk, far more than a Railway builder; installing
# one needs the download and nothing else.
#
# `latest`, or no tag at all, means the newest valhalla-tiles-* release
# published by that workflow. It is resolved through the API, NOT through
# GitHub's /releases/latest: the workflow publishes with `--latest=false` on
# purpose (tiles are a data drop, not a version of the app), so
# /releases/latest/download/... would hand back an application release, or 404.
#
# Settings (environment): VALHALLA_TILES_REPO (owner/name on GitHub),
# GITHUB_TOKEN (only needed if the repository is private).
set -euo pipefail

dest=${1:?usage: $0 <dest-dir> [tag]}
tag=${2:-latest}
repo=${VALHALLA_TILES_REPO:-ryanfio15/Crime-Prevention-and-Personal-Safety-Application}
assets=(valhalla_tiles.tar valhalla.json SHA256SUMS)

log() { echo "fetch-tiles: $*"; }
die() {
    echo "fetch-tiles: ERROR: $*" >&2
    exit 1
}

for cmd in curl jq sha256sum; do
    command -v "$cmd" > /dev/null || die "$cmd is not installed"
done

# An Authorization header only when there is a token: an empty one is rejected
# outright by the API, which would turn a public repository into a 401.
#
# Expanded below as ${auth[@]+"${auth[@]}"}, not "${auth[@]}": under `set -u`,
# bash 3.2 -- which is what /bin/bash still is on macOS -- treats an empty
# array as an unbound variable and aborts. Bash 4.4 and later do not, so this
# only shows up for someone running the script by hand on a Mac rather than in
# the build stage.
auth=()
if [[ -n ${GITHUB_TOKEN:-} ]]; then
    auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
fi

if [[ $tag == latest || -z $tag ]]; then
    log "resolving the newest valhalla-tiles-* release in $repo"
    tag=$(curl -fsSL ${auth[@]+"${auth[@]}"} \
        "https://api.github.com/repos/$repo/releases?per_page=30" | jq -r '
        [.[] | select((.tag_name | startswith("valhalla-tiles-")) and (.draft | not)
                      and (.prerelease | not) and .author.login == "github-actions[bot]")]
        | sort_by(.published_at) | last | .tag_name // empty')
    [[ -n $tag ]] || die "no valhalla-tiles-* release found in $repo; run the valhalla-tiles workflow first"
fi
log "tiles release $tag"

mkdir -p "$dest"
cd "$dest"
for asset in "${assets[@]}"; do
    log "downloading $asset"
    # --retry: a 1.1 GB transfer is long enough that one reset connection
    # should not cost the whole image build.
    curl -fL --retry 3 --retry-delay 5 --retry-connrefused \
        ${auth[@]+"${auth[@]}"} \
        -o "$asset" "https://github.com/$repo/releases/download/$tag/$asset" \
        || die "could not download $asset from release $tag"
done

# The release's own SHA256SUMS, written by the workflow next to the files it
# covers, so this checks the bytes that arrived against the bytes that were
# built. A truncated download is the failure this exists for.
log "verifying checksums"
sha256sum --quiet -c SHA256SUMS || die "checksum mismatch in $dest: the download is corrupt"

printf '%s\n' "$tag" > TILES_TAG
log "installed $tag in $dest"
ls -l
