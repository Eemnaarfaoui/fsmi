#!/bin/bash
# Runs once, the first time the pgdata volume is created, after Postgres has
# created $POSTGRES_DB. Restores any dump found in db/dumps/ (mounted at /dumps).
#
#   *.dump / *.backup  → pg_dump custom format  (pg_restore)
#   *.sql              → plain SQL              (psql)
#   *.sql.gz           → gzipped plain SQL      (gunzip | psql)
#
# Files are processed in filename order. Nothing found → empty database; create
# the schema with `docker compose run --rm ingestion alembic upgrade head`.
set -euo pipefail
shopt -s nullglob

# RESTORE_DUMPS=false starts empty even when db/dumps/ has a dump in it —
# for testing the pipeline end to end from nothing. No need to move files.
if [ "${RESTORE_DUMPS:-true}" != "true" ]; then
    echo "[restore] RESTORE_DUMPS=${RESTORE_DUMPS} — skipping dumps, empty database."
    echo "[restore] bootstrap: docker compose run --rm ingestion alembic upgrade head"
    exit 0
fi

restored=0

for f in /dumps/*.dump /dumps/*.backup; do
    echo "[restore] pg_restore $f -> $POSTGRES_DB"
    # --no-owner/--no-privileges: the dump's role names rarely exist here.
    # pg_restore continues past non-fatal errors by default but still exits
    # non-zero, so failures are reported without aborting container startup.
    pg_restore --no-owner --no-privileges \
        -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$f" \
        || echo "[restore] WARNING: pg_restore reported errors for $f (see above)"
    restored=1
done

for f in /dumps/*.sql; do
    echo "[restore] psql $f -> $POSTGRES_DB"
    psql -v ON_ERROR_STOP=0 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f "$f"
    restored=1
done

for f in /dumps/*.sql.gz; do
    echo "[restore] gunzip $f | psql -> $POSTGRES_DB"
    gunzip -c "$f" | psql -v ON_ERROR_STOP=0 -U "$POSTGRES_USER" -d "$POSTGRES_DB"
    restored=1
done

if [ "$restored" -eq 0 ]; then
    echo "[restore] no dump in /dumps — starting with an empty database."
    echo "[restore] run: docker compose run --rm ingestion alembic upgrade head"
fi
