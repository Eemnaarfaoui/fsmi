# FS Market Intelligence — Docker operations manual

The whole platform in containers: the shared PostgreSQL warehouse, the ingestion
pipeline (scraping / OCR / extraction / dbt) and the consumption layer
(FastAPI + React dashboard).

A machine running this needs **Docker Desktop and nothing else** — no Python,
Node, PostgreSQL, Tesseract or Poppler install.

- [1. What the stack contains](#1-what-the-stack-contains)
- [2. Deploying on a new machine](#2-deploying-on-a-new-machine)
- [3. Daily use](#3-daily-use)
- [4. Running the ingestion pipeline](#4-running-the-ingestion-pipeline)
- [5. Database operations](#5-database-operations)
- [6. Building the warehouse from nothing](#6-building-the-warehouse-from-nothing)
- [7. Sharing one database across a team](#7-sharing-one-database-across-a-team)
- [8. Updating after a code change](#8-updating-after-a-code-change)
- [9. Troubleshooting](#9-troubleshooting)
- [10. Design notes and gotchas](#10-design-notes-and-gotchas)

---

## 1. What the stack contains

| Service | Image from | Host URL | Purpose |
|---|---|---|---|
| `postgres` | `postgres:17` | `localhost:5434` | the warehouse — both layers read/write it |
| `ingestion` | `fs_market_intelligence_/` | <http://localhost:8501> | Streamlit QA dashboard; also the shell for scraping, OCR, extraction, alembic and dbt |
| `backend` | `Market-intelligence/backend/` | <http://localhost:8000/docs> | FastAPI read API |
| `frontend` | `Market-intelligence/fsmi/` | <http://localhost:8080> | React dashboard behind nginx |
| `pgadmin` | `dpage/pgadmin4` | <http://localhost:5050> | database browser, warehouse pre-registered |

Inside the compose network services address each other by name — `postgres:5432`,
`backend:8000`. The host ports above only matter from outside Docker.

```
Fs_Market_Intel_Plat/                 ← this repo (deployment)
├── docker-compose.yml
├── .env                              ← secrets, gitignored
├── .env.example
├── db/
│   ├── dump-local-db.ps1             ← snapshot the database
│   ├── dumps/                        ← seed dump, restored on first boot
│   ├── init/10-restore.sh
│   └── pgadmin/servers.json
├── fs_market_intelligence_/          ← submodule: ingestion layer
│   ├── Dockerfile
│   └── docker/dbt/profiles.yml
└── Market-intelligence/              ← submodule: consumption layer
    ├── backend/Dockerfile
    └── fsmi/Dockerfile + nginx.conf
```

Every Dockerfile lives **inside** the project it builds, so each repo stays
independently buildable and keeps its own git history.

---

## 2. Deploying on a new machine

### 2.1 Install Docker Desktop

<https://www.docker.com/products/docker-desktop/> — then launch it and wait for
the whale icon to stop animating. Verify:

```powershell
docker info --format "{{.ServerVersion}}"
```

### 2.2 Clone the platform

Submodules included — without the flag the two project folders arrive empty:

```powershell
git clone --recurse-submodules https://github.com/<you>/<deploy-repo>.git
cd <deploy-repo>
```

Forgot the flag? `git submodule update --init --recursive`.

### 2.3 Configure

```powershell
Copy-Item .env.example .env
notepad .env
```

Set at minimum:

| Variable | Notes |
|---|---|
| `DB_PASSWORD` | any value — it creates the container's postgres user |
| `NANONETS_API_KEY` | needed only for the annexe vision fallback |

Everything else has a working default. Full reference in [`.env.example`](.env.example).

### 2.4 Bring the data

On the machine that already has data:

```powershell
.\db\dump-local-db.ps1
```

That writes `db\dumps\fs_market_intelligence.dump` (~12 MB — it compresses about
15×). Copy that one file into `db\dumps\` on the new machine. **Do this before
the first `up`** — the restore only fires while Postgres initialises an empty
data volume.

> Do not copy `data/` (~2 GB of source PDFs). Everything extracted from them is
> already in the dump, and they can be re-scraped. See [4.2](#42-scraping).

### 2.5 Start

```powershell
docker compose up -d --build
```

First build is 15–30 minutes, almost all of it the ingestion image's
`pip install`. Later builds are seconds.

### 2.6 Verify

```powershell
docker compose ps
```

All five `running`, `postgres` `healthy`. Then:

```powershell
# the dump loaded — expect ai, bronze, clean, dwh, marts, ops, public, ref, staging
docker compose exec postgres psql -U postgres -d fs_market_intelligence -c "\dn"

# OCR toolchain survived the move to Linux — MUST list fra and ara
docker compose exec ingestion python -c "import pytesseract; print(pytesseract.get_languages())"

# the container reaches the database
docker compose exec ingestion sh -c "cd dbt && dbt debug"

# the API answers
curl http://localhost:8000/api/insurance/companies
```

Then open <http://localhost:8080>. If it renders numbers, every layer works.

---

## 3. Daily use

Run everything from the folder holding `docker-compose.yml`. You never `cd` into
the sub-projects, and you never "enter" a container — `docker compose exec` sends
the command inside for you.

Use **PowerShell**, not cmd.exe. `docker` works in both, but the `.ps1` scripts
and `Get-ChildItem` / `Copy-Item` / `$env:` syntax need PowerShell.

```powershell
docker compose up -d          # start everything (safe to re-run)
docker compose ps             # what is running
docker compose logs -f backend    # follow one service
docker compose restart backend
docker compose down           # stop; database kept
docker compose down -v        # stop AND DELETE the database
```

`up -d` is the only one needed day to day — after a reboot, after Docker Desktop
restarts, or any time something looks stopped.

**Never use the ▶ Run button in Docker Desktop's Images tab.** It creates an
unconfigured container outside the compose network, with no `.env` and no
database access. Those are the randomly-named containers (`quirky_torvalds`…)
that clutter the list. Clean them up with `docker rm -f <name>`.

---

## 4. Running the ingestion pipeline

Every command is `docker compose exec ingestion <command>`. Most extraction
commands accept `--company <CODE>` and `--year <YYYY>` or `--year 2022-2024`.

Full list of subcommands:

```powershell
docker compose exec ingestion python -m src.extraction.cli --help
docker compose exec ingestion python -m src.extraction.cli load-staging --help
```

### 4.1 The pipeline in order

```powershell
# 1. scrape PDFs into data/raw-reports-*/
docker compose exec ingestion python run_scraper.py --source cmf --download

# 2. register them in ops.report_file
docker compose exec ingestion python -m src.extraction.cli discover

# 3. (optional) flag image-only PDFs for OCR
docker compose exec ingestion python -m src.extraction.cli ocr --detect

# 4. bilan (actif/passif) → output/<CO>/<CO>_<YEAR>.json
docker compose exec ingestion python -m src.extraction.cli bilan-extract

# 5. annexe tables → output_docling/<CO>/*.csv
docker compose exec ingestion python -m src.extraction.cli annexes-extract

# 6. load everything into staging.financial_cell  ← the step you run most
docker compose exec ingestion python -m src.extraction.cli load-staging

# 7. audit completeness against the taxonomy
docker compose exec ingestion python -m src.extraction.cli audit-completeness

# 8. validate + score — run LAST, after any scaffolding and remaps
docker compose exec ingestion python -m src.extraction.cli validate-staging --rescore

# 9. build clean / dwh / marts — this is what the dashboard reads
docker compose exec ingestion sh -c "cd dbt && dbt build"

# 10. AI layer (reads marts.vw_insurance_analytics, so run it after dbt)
docker compose exec ingestion python -m src.extraction.cli ai-run
```

`sync` collapses steps 1, 2 and 4 into one call:

```powershell
docker compose exec ingestion python -m src.extraction.cli sync --year 2024
```

> The project README documents steps 4 and 5 as `extract` and `docling-extract`.
> Those were renamed to `bilan-extract` and `annexes-extract`; the names above are
> what the CLI actually accepts.

### 4.2 Scraping

```powershell
# dry run — list what the source has, download nothing
docker compose exec ingestion python run_scraper.py --source cmf

docker compose exec ingestion python run_scraper.py --source cmf --download
docker compose exec ingestion python run_scraper.py --source cmf --company STAR --download
docker compose exec ingestion python run_scraper.py --source cmf --year 2022-2024 --download
docker compose exec ingestion python run_scraper.py --source ftusa --download
docker compose exec ingestion python run_scraper.py --source cga --download
```

Start with a dry run, and with `--company` / `--year` on a first real pull — a
full CMF fetch is hours of downloading plus OCR.

Downloaded PDFs land in `fs_market_intelligence_\data\raw-reports-*\` **on the
host**, not inside the container: those folders are bind-mounted, so they survive
rebuilds and `docker compose down -v`, and you can open them in Explorer.

The scraper decides what to download by scanning that folder, **not** the
database. So an empty `data/` means it re-downloads everything, even with a
restored database — and copying PDFs in makes it skip them correctly.

### 4.3 Sector and survey data

```powershell
docker compose exec ingestion python -m src.extraction.cli ftusa-extract
docker compose exec ingestion python -m src.extraction.cli cga-extract
docker compose exec ingestion python -m src.extraction.cli load-sector
docker compose exec ingestion python -m src.extraction.cli validate-sector
docker compose exec ingestion python -m src.extraction.cli load-survey
```

### 4.4 Fixing extraction problems

```powershell
# annexe column mislabelled by OCR — inspect, then rename
docker compose exec ingestion python -m src.extraction.cli remap-column --company STAR --year 2022 --section annexe_13 --list
docker compose exec ingestion python -m src.extraction.cli remap-column --company STAR --year 2022 --section annexe_13 --from divers__2 --to transport

# Nanonets vision fallback for annexe pages the extractor failed on
docker compose exec ingestion python -m src.extraction.cli annexes-extract-vision

# raw pdfplumber table dump, for diagnosing a bad page
docker compose exec ingestion python -m src.extraction.cli raw-tables
```

`remap-column` is a post-load touch-up and is erased if you reload that slice —
`load-staging` re-inserts the original label.

### 4.5 dbt

```powershell
docker compose exec ingestion sh -c "cd dbt && dbt build"      # run + test
docker compose exec ingestion sh -c "cd dbt && dbt run"        # models only
docker compose exec ingestion sh -c "cd dbt && dbt test"
docker compose exec ingestion sh -c "cd dbt && dbt run --select marts"
docker compose exec ingestion sh -c "cd dbt && dbt debug"      # connection check
```

`cd dbt` is required — dbt must run from the project directory. The profile comes
from `/app/docker/dbt/profiles.yml` via `DBT_PROFILES_DIR`, driven entirely by
environment variables, so it works unchanged on any machine.

### 4.6 Long-running jobs

`exec` dies if you close the terminal. For a full scrape or extraction run,
detach it:

```powershell
docker compose exec -d ingestion python run_scraper.py --source cmf --download
docker compose logs -f ingestion
```

Or write the output to the bind-mounted `logs/` folder so you can read it from
Windows:

```powershell
docker compose exec -d ingestion sh -c "python run_scraper.py --source cmf --download > /app/logs/scrape.log 2>&1"
Get-Content fs_market_intelligence_\logs\scrape.log -Wait
```

### 4.7 Streamlit QA dashboard

<http://localhost:8501> — `app.py` plus the pages in `pages/`, for reviewing and
editing staged cells. It runs as a service and needs no command.

---

## 5. Database operations

### 5.1 Connecting

```powershell
# no client needed
docker compose exec postgres psql -U postgres -d fs_market_intelligence

# from Windows, if you have psql
psql -h localhost -p 5434 -U postgres -d fs_market_intelligence
```

Or pgAdmin at <http://localhost:5050> — no login, warehouse already registered,
database password on first expand.

Useful `psql`: `\dn` schemas · `\dt marts.*` tables in a schema · `\d+ table`
structure · `\q` quit.

### 5.2 Schemas

| Schema | Owner | Contents |
|---|---|---|
| `ref` | alembic + `seed-ref` | reference data from `seeds/*.csv` |
| `ops` | alembic | `report_file` — which PDFs are processed |
| `staging` | pipeline | `financial_cell`, `sector_cell`, survey |
| `clean` | dbt — 1 model | `statement_tier` only |
| `dwh` | dbt — 12 models | `dim_*` / `fct_*` — **the API reads this** |
| `marts` | dbt — 10 models | `profile_*` / `mart_*` — Power BI and the AI engine |
| `ai` | `ai-run` | health scores, benchmarks, forecasts, narratives |
| `public` | alembic | `alembic_version` |
| `bronze` | **nobody — dormant** | superseded chain, see below |

`clean`, `dwh` and `marts` are rebuildable in minutes with `dbt build`. What is
expensive to lose is `staging`, `ref` and `ops` — that represents every PDF
scraped, OCR'd and pushed through Nanonets.

### 5.3 Dead objects — do not read from these

A superseded chain still sits in the database. Nothing writes to it — the code
that did was deleted — and nothing reads it, but it holds plausible-looking
figures frozen at the point the chain was abandoned:

| Object | Rows |
|---|---|
| `bronze.report_line` | 51 568 |
| `bronze.report_line_annexe` | 4 634 |
| `bronze.quality_event` | 1 917 |
| `bronze.report_file` | 839 |
| `clean.statement_line`, `clean.validation_result`, `clean.extraction` | not dbt models |
| `marts.v_actif_*`, `v_passif_*`, `v_annexe_12`…`v_annexe_15` | 8 views over `clean.statement_line` |
| `marts.mart_company_*`, `marts.kpi_*` | 6 tables, not dbt-managed |

The project README documents the first group as dormant — *"rien de vivant ne la
lit"* — and `pages/Warehouse.py` already excludes `bronze` from its schema
browser. `src/extraction/cmf/load_bronze.py` and `src/silver/validator.py`, which
populated it, no longer exist.

The live lineage is `staging.financial_cell` → 12 `dwh` models → 10 `marts`
models. Column-level detail in [MARTS_REFERENCE.md](MARTS_REFERENCE.md).

None of these objects would exist on a from-scratch build — they survive only
because they are carried in the dump.

### 5.4 Backups

```powershell
New-Item -ItemType Directory -Force db\backups
.\db\dump-local-db.ps1 -OutFile "db\backups\fsmi-$(Get-Date -Format yyyy-MM-dd).dump"
```

Take one before anything risky — a migration, a large dbt change, any
`down -v`. `docker compose down -v` is one character away from "stop the stack"
and deletes the volume permanently.

Keep backups in `db\backups\`, **not** `db\dumps\`: the init script restores
*every* `.dump` it finds in `db/dumps/`, in filename order, so a pile of
snapshots there would all replay on the next fresh start. `db\dumps\` holds
exactly one file — the seed for new machines.

### 5.5 Restoring

The automatic restore only runs when the data volume is created. To load a dump:

```powershell
# put the dump in db\dumps\ (and move any other .dump out), then
docker compose down -v
docker compose up -d
```

To restore into a **running** stack without wiping the volume — `db/dumps` is
already mounted at `/dumps`:

```powershell
docker compose exec postgres pg_restore --clean --if-exists --no-owner --no-privileges `
  -U postgres -d fs_market_intelligence /dumps/fs_market_intelligence.dump
```

`--clean` drops and recreates every object in the dump, replacing current
contents. `pg_restore` exits non-zero on ignorable warnings — check the messages
rather than the exit code alone.

### 5.6 Migrations

```powershell
docker compose exec ingestion alembic current
docker compose exec ingestion alembic upgrade head
docker compose exec ingestion alembic history
```

Alembic owns `ref`, `ops`, `staging`, `ai`. It deliberately ignores `clean`,
`dwh` and `marts` — dbt rebuilds those and they are never `ALTER`ed.

---

## 6. Building the warehouse from nothing

The real end-to-end test: it proves the pipeline works on a machine with no data,
rather than proving a dump restores.

```powershell
docker compose down -v            # DELETES the current database
$env:RESTORE_DUMPS = "false"      # ignore db/dumps/ even if a dump sits there
docker compose up -d

# schemas, then the 13 ref.* tables from seeds/*.csv
docker compose exec ingestion alembic upgrade head
docker compose exec ingestion python -m src.extraction.cli seed-ref

# a narrow slice, not the whole corpus
docker compose exec ingestion python run_scraper.py --source cmf --company STAR --year 2022-2023 --download
docker compose exec ingestion python -m src.extraction.cli discover
docker compose exec ingestion python -m src.extraction.cli bilan-extract
docker compose exec ingestion python -m src.extraction.cli load-staging
docker compose exec ingestion sh -c "cd dbt && dbt build"
```

Then open <http://localhost:8080>. Numbers rendering means every layer worked from
an empty database.

Back to real data:

```powershell
docker compose down -v
Remove-Item Env:\RESTORE_DUMPS
docker compose up -d
```

Use `alembic upgrade head`, not `extract-cli init-db`. Both create the tables,
but only alembic stamps the version table so later migrations apply cleanly.

`RESTORE_DUMPS` is read **only** when the volume is created — flipping it against
an existing database does nothing.

---

## 7. Sharing one database across a team

Dumps do not merge. If two people each add data to their own copy, there is no
way to combine them — restoring one overwrites the other. For a team, stop
copying the database and share one.

**Simplest: one machine hosts everything.** The ports bind `0.0.0.0`, so the
dashboard is already reachable across the network. Everyone else just opens a
browser at `http://<host-ip>:8080` (find it with `ipconfig`). No Docker, no
clone, no copy of the data, one set of numbers.

**Someone who needs to run the pipeline from their own machine** points at the
shared warehouse in their `.env`:

```
DB_HOST=192.168.1.42     # the host machine's IP
DB_PORT=5434
```

then `docker compose up -d ingestion` — writing straight into the shared database
with no local Postgres.

**Not on the same network?** Put Postgres on a managed service (Neon, Supabase,
Azure Database for PostgreSQL) and point `DB_HOST` there. Nothing else changes.

On a shared host, remember pgAdmin on 5050 has **no login** — anyone on the
network gets full database access. Bind it to `127.0.0.1:5050:80`, or enable real
logins (see [10](#10-design-notes-and-gotchas)).

---

## 8. Updating after a code change

Source is copied into the images, not mounted, so a code change needs a rebuild.
Rebuilds are fast — only the `COPY` layer is invalidated.

```powershell
# after changing the ingestion layer
git -C fs_market_intelligence_ pull
docker compose up -d --build ingestion

# after changing the consumption layer
git -C Market-intelligence pull
docker compose up -d --build backend frontend
```

`requirements.txt` or `package.json` changing means a slower rebuild — that
invalidates the dependency layer.

Because the projects are submodules, the parent repo pins a specific commit of
each. After pulling new work, re-pin it:

```powershell
git submodule update --remote --merge
git add fs_market_intelligence_ Market-intelligence
git commit -m "Bump submodules"
git push
```

When you change code *inside* a submodule: commit and push in that repo first,
then re-pin in the parent. Always that order — a fresh clone can only fetch
commits that exist on the project's own remote.

---

## 9. Troubleshooting

**`Get-ChildItem is not recognized`** — you are in cmd.exe. Type `powershell`.

**Port already in use** — change the mapping in `.env`
(`FRONTEND_HOST_PORT`, `BACKEND_HOST_PORT`, `POSTGRES_HOST_PORT`,
`STREAMLIT_HOST_PORT`, `PGADMIN_HOST_PORT`), then `docker compose up -d`.

**A service says `unhealthy` but works** — check the probe before the app:

```powershell
docker inspect <container> --format "{{json .State.Health}}"
```

**Dashboard loads but charts are empty** — the API is reaching a database without
`dwh`/`marts` data:

```powershell
docker compose logs backend
docker compose exec postgres psql -U postgres -d fs_market_intelligence -c "\dt marts.*"
```

Empty means `dbt build` has not run.

**Database seems empty after the first `up`** — the dump was not in `db\dumps\`
in time. `docker compose down -v`, put it there, `docker compose up -d`.

**`docker compose up` wants to rebuild unexpectedly** — an edited Dockerfile or
changed build arg. `docker compose build <service>` to see what it does.

**Container restarting in a loop** — read its logs; the reason is almost always
in the last few lines:

```powershell
docker compose logs --tail 30 <service>
```

**Reclaiming disk** — images and build cache live in
`%LOCALAPPDATA%\Docker\wsl\disk\docker_data.vhdx`:

```powershell
docker system df          # what is using space
docker builder prune      # drop build cache; rebuilds get slower
docker system prune -a    # also drop unused images
```

Neither touches the `pgdata` volume — only `docker compose down -v` does.

---

## 10. Design notes and gotchas

**Postgres version must be ≥ the one that made the dump.** Compose pins
`postgres:17` because the dev machine runs 17; v16's `pg_restore` cannot read a
v17 dump. Check with `pg_dump --version`.

**Ports.** Postgres maps to host **5434**, not 5433, so it does not collide with
a PostgreSQL installed on Windows. Both can run simultaneously — they are
separate databases that happen to share a name. Which one your code hits depends
on how you launch it: `docker compose exec` → the container; a local `.venv` →
still `localhost:5433`. Do not run the pipeline both ways and expect one result.

**`.env` is never baked into an image.** Each project's `.env` is excluded by
`.dockerignore`; compose injects values instead. Environment variables outrank
`.env` in pydantic-settings, so nothing stale leaks in.

**Windows paths are overridden.** `config/settings.py` defaults `tesseract_cmd`
and `poppler_path` to `C:\Program Files\...`; the image sets
`TESSERACT_CMD=/usr/bin/tesseract` and `POPPLER_PATH=/usr/bin`.

**dbt profile.** The repo's `dbt/profiles.yml` is gitignored and hardcodes
`localhost:5433`. The image ships `docker/dbt/profiles.yml` and sets
`DBT_PROFILES_DIR`, so the container never depends on that file. `dbt deps` runs
at build time, so `dbt_packages/` is baked in.

**Bank endpoints.** `backend/database.py` falls back to a database literally
named `FS B` when `DB_BANKS_NAME` is unset. Compose sets it to `DB_NAME` so
`/api/banks/*` hits the same warehouse. If that data really lives in a separate
database, add a second dump and a `createdb` step.

**The ingestion image is slimmed deliberately.** `requirements.txt` lists
`paddlepaddle`, `paddleocr`, `selenium`, `playwright` and `webdriver-manager`,
but no module in `src/` imports any of them — the scrapers are pure `requests` +
BeautifulSoup, and `src/ocr/ocr_engine.py` is Tesseract-only. `SLIM_DEPS=true`
(default) drops them: ~3 GB and most of the build time. Set `SLIM_DEPS=false` to
install `requirements.txt` verbatim. The image is ~1.7 GB with slimming.

**`ocrmypdf` is installed even though `requirements.txt` omits it**, because
`bilan-extract` shells out to it inline for scanned PDFs and the `ocr`
subcommand is built on it. Without it those files are skipped with "ocrmypdf
binary not found".

**docling / torch are excluded by default** (~3 GB). Only
`annexes-extract` via the docling backend needs them: set `WITH_DOCLING=true` in
`.env` and rebuild. Model downloads land in the `model_cache` volume, fetched
once rather than on every restart.

**Python 3.12 in the images**, not the 3.13 of the local venv — paddle and
friends publish reliable cp312 Linux wheels, and no 3.13-only syntax is used.

**pgAdmin runs with no authentication** (`PGADMIN_CONFIG_SERVER_MODE: "False"`).
Fine locally. On a reachable host, either change the mapping to
`127.0.0.1:5050:80` or set both `PGADMIN_CONFIG_SERVER_MODE` and
`PGADMIN_CONFIG_MASTER_PASSWORD_REQUIRED` to `"True"` to require the
`PGADMIN_EMAIL` / `PGADMIN_PASSWORD` login. Its email must not use a reserved TLD
like `.local` — pgAdmin validates it at startup and crash-loops if it fails.

**Do not delete the `.git` folders** in either project. They are two separate
GitHub repositories with different owners, wired in here as submodules. Deleting
them discards both histories and both remotes — and `git pull` is how you ship
updates to a deployment machine.

**Rotate `NANONETS_API_KEY`.** The current value was committed to git history
(there is a TODO about it in the project's `.env`).
