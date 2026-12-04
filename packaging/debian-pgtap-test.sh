#!/usr/bin/env bash
# Run the pgTAP suite (test/pgclone_test.sql) against the built Debian
# packages, one PostgreSQL major version per throwaway container.
#
#   packaging/debian-pgtap-test.sh [--dry-run] [--platform=linux/amd64]
#                                  [version ...]
#
# Needs the .debs from packaging/debian-docker-build.sh in ./build-debian/.
# Default versions: 14 15 16 17 18 19. The source database is a second
# database in the same cluster, loaded from test/fixtures/seed.sql and
# reached over loopback TCP, so no second server is needed.
#
# Scope: only the pgTAP suite. The shell suites run by test/run_tests.sh
# (loopback DDL, async, snapshot, chaos, ...) are not run here.
set -euo pipefail

DRY_RUN=0
PLATFORM=()
while [[ "${1:-}" == --* ]]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --platform=*) PLATFORM=(--platform "${1#--platform=}") ;;
        *) echo "unknown option: $1" >&2; exit 1 ;;
    esac
    shift
done
VERSIONS=("$@")
if [[ ${#VERSIONS[@]} -eq 0 ]]; then
    VERSIONS=(14 15 16 17 18 19)
fi
IMAGE="${PGCLONE_DEB_IMAGE:-debian:trixie}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${ROOT}/build-debian"

INNER='
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
V="${PGV}"
apt-get update -qq
apt-get install -y -qq --no-install-recommends postgresql-common curl ca-certificates >/dev/null
/usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y >/dev/null 2>&1
apt-get install -y -qq --no-install-recommends "postgresql-${V}" "postgresql-${V}-pgtap" >/dev/null
apt-get install -y -qq "/out/postgresql-${V}-pgclone_"*"_$(dpkg --print-architecture).deb" >/dev/null

CONF="/etc/postgresql/${V}/main/postgresql.conf"
echo "shared_preload_libraries = '"'"'pgclone'"'"'" >> "${CONF}"
echo "max_worker_processes = 32" >> "${CONF}"
pg_ctlcluster "${V}" main start
sleep 2

as_pg() { su postgres -c "$1"; }
as_pg "psql -qc \"ALTER USER postgres PASSWORD '"'"'testpass'"'"'\""
as_pg "psql -qc \"CREATE DATABASE source_db\""
as_pg "psql -qc \"CREATE DATABASE target_db\""
as_pg "psql -q -d source_db -f /src/test/fixtures/seed.sql" >/dev/null
CONNINFO="host=localhost dbname=source_db user=postgres password=testpass"
as_pg "psql -q -d target_db -c \"CREATE EXTENSION pgtap\" -c \"CREATE EXTENSION pgclone\""
as_pg "psql -q -d target_db -c \"ALTER DATABASE target_db SET app.source_conninfo = '"'"'${CONNINFO}'"'"'\""

as_pg "psql -d target_db -f /src/test/pgclone_test.sql" > /tmp/tap.out 2>&1 || true
ok=$(grep -cE "^ ok " /tmp/tap.out || true)
notok=$(grep -cE "^ not ok " /tmp/tap.out || true)
echo "PG ${V}: ok=${ok} notok=${notok}"
if [[ "${notok}" != 0 || "${ok}" == 0 ]]; then
    grep -E "^ not ok|Failed test|ERROR" /tmp/tap.out | head -20 || true
    exit 1
fi
'

if [[ "${DRY_RUN}" == 1 ]]; then
    echo "[dry-run] would run pgTAP in ${IMAGE} for PG: ${VERSIONS[*]} using debs in ${OUT}"
    exit 0
fi

command -v docker >/dev/null || { echo "docker not found" >&2; exit 1; }
[[ -d "${OUT}" ]] || { echo "${OUT} missing: run packaging/debian-docker-build.sh first" >&2; exit 1; }

FAILED=()
for v in "${VERSIONS[@]}"; do
    if ! docker run --rm ${PLATFORM[@]+"${PLATFORM[@]}"} -e PGV="${v}" \
        -v "${ROOT}:/src:ro" -v "${OUT}:/out:ro" "${IMAGE}" bash -c "${INNER}"; then
        FAILED+=("${v}")
    fi
done

if [[ ${#FAILED[@]} -gt 0 ]]; then
    echo "pgTAP FAILED on PG: ${FAILED[*]}" >&2
    exit 1
fi
echo "pgTAP OK on PG: ${VERSIONS[*]}"
