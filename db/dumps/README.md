# Database dumps

Drop a dump of `fs_market_intelligence` here **before the first**
`docker compose up`. The init script `db/init/10-restore.sh` loads it
automatically while the `postgres` container initialises its empty data volume.

Accepted: `*.dump` / `*.backup` (pg_dump custom format), `*.sql`, `*.sql.gz`.

Create one from your current local Postgres on port 5433:

```powershell
..\dump-local-db.ps1
```

or by hand:

```powershell
pg_dump -h localhost -p 5433 -U postgres -Fc -f fs_market_intelligence.dump fs_market_intelligence
```

> The restore only fires on a **fresh** volume. To reload after the database
> already exists: `docker compose down -v` (this deletes the current data),
> then `docker compose up -d`.

Dumps are gitignored — they are large and contain the full warehouse.
