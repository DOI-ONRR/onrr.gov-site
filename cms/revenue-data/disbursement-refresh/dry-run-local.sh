#!/usr/bin/env bash
#
# dry-run-local.sh
# Validate load-disbursement.sql end-to-end against the LOCAL Directus Postgres (the
# `database` docker container) using the checked-in cms/revenue-data/*.csv as stand-in
# export data. The whole load runs inside a transaction that is ROLLED BACK, so local
# data is never changed — this only proves the SQL parses, the guards pass, the FK
# mapping resolves, and the TRUNCATE+reload works against the real schema.
#
#   ./dry-run-local.sh
#
# Requires: the `database` container running (postgres:16, db=directus, user=directus).
set -euo pipefail

CONTAINER="${PGCONTAINER:-database}"
DB="${PGDB:-directus}"
DBUSER="${PGUSER:-directus}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CSV_DIR="$(cd "$HERE/.." && pwd)"            # cms/revenue-data (holds the seed CSVs)
LOAD_SQL="$HERE/load-disbursement.sql"
CDIR="/tmp/disb_dry"                          # path INSIDE the container

echo "== dry run: $LOAD_SQL against container '$CONTAINER' (db=$DB), ROLLBACK at end =="

docker exec "$CONTAINER" bash -lc "rm -rf $CDIR && mkdir -p $CDIR"
for f in period fund location commodity disbursement; do
  [ -f "$CSV_DIR/$f.csv" ] || { echo "missing $CSV_DIR/$f.csv"; exit 1; }
  docker cp "$CSV_DIR/$f.csv" "$CONTAINER:$CDIR/$f.csv"
done

# Build a dry-run copy of the load SQL:
#  - point every \copy at the in-container /tmp path
#  - strip the trailing commented COMMIT and force an explicit ROLLBACK
TMP_SQL="$(mktemp)"
trap 'rm -f "$TMP_SQL"' EXIT
sed -E "s#\\\\copy (stg_[a-z]+) +FROM '([a-z]+\.csv)'#\\\\copy \1 FROM '$CDIR/\2'#" "$LOAD_SQL" \
  | sed -E "s/^-- COMMIT;.*$//" \
  > "$TMP_SQL"

# --simulate-upgrade: reproduce the upgrade failure mode locally by nulling out every
# dimension legacy_id right after BEGIN (inside the rolled-back txn). If the load still
# resolves every fact FK, the natural-key matching is proven independent of legacy_id.
if [ "${1:-}" = "--simulate-upgrade" ]; then
  echo "(simulating upgrade: dimension legacy_id set NULL before load)"
  sed -i.bak "s#^CREATE EXTENSION IF NOT EXISTS pgcrypto;.*#&\n\\\\echo (sim) nulling dimension legacy_id\nUPDATE period SET legacy_id=NULL; UPDATE fund SET legacy_id=NULL; UPDATE location SET legacy_id=NULL; UPDATE commodity SET legacy_id=NULL;#" "$TMP_SQL"
  rm -f "$TMP_SQL.bak"
fi
printf '\n\\echo (dry run) rolling back — no changes persisted\nROLLBACK;\n' >> "$TMP_SQL"

docker cp "$TMP_SQL" "$CONTAINER:$CDIR/load.dryrun.sql"
docker exec -i "$CONTAINER" psql -U "$DBUSER" -d "$DB" -v ON_ERROR_STOP=1 -f "$CDIR/load.dryrun.sql"
rc=$?

docker exec "$CONTAINER" bash -lc "rm -rf $CDIR" || true

if [ $rc -eq 0 ]; then
  echo "== DRY RUN PASSED (transaction rolled back; local data unchanged) =="
else
  echo "== DRY RUN FAILED (rc=$rc) — see the error above =="
fi
exit $rc
