#!/usr/bin/env bash
# Build, lint and test the Debian packages inside a throwaway container,
# for every PostgreSQL major version supported by PGDG (14+).
#
#   packaging/debian-docker-build.sh [--dry-run] [--no-test]
#                                    [--platform=linux/amd64] [debian-image]
#
# Output (.deb, .changes, lintian.txt) goes to ./build-debian/ and the
# source tree is never modified (it is copied into the container).
set -euo pipefail

DRY_RUN=0
RUN_TESTS=1
PLATFORM=()
while [[ "${1:-}" == --* ]]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --no-test) RUN_TESTS=0 ;;
        --platform=*) PLATFORM=(--platform "${1#--platform=}") ;;
        *) echo "unknown option: $1" >&2; exit 1 ;;
    esac
    shift
done
IMAGE="${1:-debian:trixie}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${ROOT}/build-debian"

INNER='
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends \
    build-essential devscripts debhelper fakeroot lintian rsync curl \
    ca-certificates postgresql-common
# PGDG apt repository: provides PostgreSQL 14-19 and their -server-dev packages.
/usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y
apt-get install -y -qq postgresql-server-dev-all

mkdir -p /work/pgclone
rsync -a --exclude .git --exclude "*.zip" --exclude "*.dylib" \
    --exclude "*.o" --exclude "*.so" --exclude build-debian /src/ /work/pgclone/
cd /work/pgclone
pg_buildext updatecontrol
dpkg-buildpackage -us -uc -b
cd /work
mkdir -p /out
cp -v ./*.deb ./*.changes ./*.buildinfo /out/
lintian --info --display-info --pedantic ./*.changes | tee /out/lintian.txt || true

'

# Test phase runs in a fresh container (only the built .debs are mounted) so it
# needs little disk. One major version at a time, purged afterwards.
TEST='
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends postgresql-common curl ca-certificates
/usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y
arch=$(dpkg --print-architecture)
versions=$(ls /out/postgresql-*-pgclone_*_${arch}.deb | grep -v dbgsym \
    | sed -E "s/.*postgresql-([0-9]+)-pgclone_.*/\1/" | sort -n)
for v in ${versions}; do
    echo "--- PostgreSQL ${v} ---"
    apt-get install -y -qq --no-install-recommends "postgresql-${v}" >/dev/null
    apt-get install -y -qq "/out/postgresql-${v}-pgclone_"*"_${arch}.deb" >/dev/null
    sh /src/debian/tests/installcheck
    pg_dropcluster --stop "${v}" main
    apt-get purge -y -qq "postgresql-${v}" "postgresql-${v}-pgclone" >/dev/null
    apt-get clean
done
echo "=== installcheck OK ==="
'

CMD=(docker run --rm ${PLATFORM[@]+"${PLATFORM[@]}"} -v "${ROOT}:/src:ro" -v "${OUT}:/out" \
    "${IMAGE}" bash -c "${INNER}")

if [[ "${DRY_RUN}" == 1 ]]; then
    echo "[dry-run] would run in ${IMAGE}: build + lintian (+ installcheck: ${RUN_TESTS}), output to ${OUT}"
    exit 0
fi

command -v docker >/dev/null || { echo "docker not found" >&2; exit 1; }
mkdir -p "${OUT}"
"${CMD[@]}"
if [[ "${RUN_TESTS}" == 1 ]]; then
    docker run --rm ${PLATFORM[@]+"${PLATFORM[@]}"} -v "${ROOT}:/src:ro" -v "${OUT}:/out:ro" "${IMAGE}" bash -c "${TEST}"
fi
echo "Artifacts in ${OUT}"
