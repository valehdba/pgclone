#!/usr/bin/env bash
# Build and lint the Debian package inside a throwaway container.
#
#   packaging/debian-docker-build.sh [--dry-run] [debian-image]
#
# Output (.deb, .changes, lintian.txt) goes to ./build-debian/ and the
# source tree is never modified (it is copied into the container).
set -euo pipefail

DRY_RUN=0
if [[ "${1:-}" == "--dry-run" ]]; then
    DRY_RUN=1
    shift
fi
IMAGE="${1:-debian:trixie}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${ROOT}/build-debian"

INNER='
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends \
    build-essential devscripts debhelper fakeroot lintian rsync \
    postgresql-common postgresql-server-dev-all
# Use the PGDG repository layout expected by pg_buildext.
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

CMD=(docker run --rm -v "${ROOT}:/src:ro" -v "${OUT}:/out" "${IMAGE}" bash -c "${INNER}")

if [[ "${DRY_RUN}" == 1 ]]; then
    echo "[dry-run] would run: docker run --rm -v ${ROOT}:/src:ro -v ${OUT}:/out ${IMAGE} bash -c <build script>"
    exit 0
fi

command -v docker >/dev/null || { echo "docker not found" >&2; exit 1; }
mkdir -p "${OUT}"
"${CMD[@]}"
echo "Artifacts in ${OUT}"
