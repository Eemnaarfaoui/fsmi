# FS Market Intelligence — Docker deployment

Runs the whole platform on any machine with Docker: the shared Postgres
warehouse, the ingestion pipeline (scraping / OCR / extraction / dbt) and the
consumption layer (FastAPI + React dashboard).

```
Fs_Market_Intel_Plat/
├── docker-compose.yml          ← orchestrates the 4 services
├── .env                        ← your secrets (gitignored; copy from .env.example)
├── db/
│   ├── dump-local-db.ps1       ← snapshot your current dev database
│   ├── dumps/                  ← put the .dump here; restored on first boot
│   └── init/10-restore.sh
├── fs_market_intelligence_/    ← repo 1 (ingestion) — own git history
│   ├── Dockerfile
│   └── docker/dbt/profiles.yml
└── Market-intelligence/        ← repo 2 (consumption) — own git history
    ├── backend/Dockerfile
    └── fsmi/Dockerfile + nginx.conf
```

| Service     | Image built from                | Host port | What it is |
|-------------|---------------------------------|-----------|------------|
| `postgres`  | `postgres:17`                   | 5434      | shared warehouse, data in the `pgdata` volume |
| `ingestion` | `fs_market_intelligence_/`      | 8501      | Streamlit QA dashboard; also the shell for scraping/OCR/alembic/dbt |
| `backend`   | `Market-intelligence/backend/`  | 8000      | FastAPI (`/docs` for the API browser) |
| `frontend`  | `Market-intelligence/fsmi/`     | 8080      | React SPA behind nginx, proxying `/api` → `backend:8000` |
| `pgadmin`   | `dpage/pgadmin4`                | 5050      | database browser, warehouse pre-registered |

Inside the compose network the services reach each other by name
(`postgres:5432`, `backend:8000`) — the host ports only matter from outside.

---

## First run on a new machine

**1. Install Docker Desktop** (Windows/macOS) or Docker Engine + compose plugin
(Linux). Nothing else — no Python, Node, Tesseract or Poppler needed.

**2. Clone the platform**, submodules included:

```powershell
git clone --recurse-submodules https://github.com/<you>/<deploy-repo>.git
cd <deploy-repo>
```

That brings down the deployment files plus both projects at their pinned
commits. If you forget the flag, `fs_market_intelligence_/` and
`Market-intelligence/` arrive empty — fix it with
`git submodule update --init --recursive`.

**3. Configure**

```powershell
Copy-Item .env.example .env
# edit .env → set DB_PASSWORD, NANONETS_API_KEY
```

**4. Bring the data across.** On your current machine:

```powershell
.\db\dump-local-db.ps1          # writes db\dumps\fs_market_intelligence.dump
```

Copy that file into `db/dumps/` on the target machine. It is restored
automatically the first time the `postgres` container starts.

**5. Start**

```powershell
docker compose up -d --build
```

First build takes 15–30 min (paddleocr/opencv dominate). Then:

- dashboard → <http://localhost:8080>
- API docs  → <http://localhost:8000/docs>
- Streamlit → <http://localhost:8501>
- pgAdmin   → <http://localhost:5050>

pgAdmin runs in desktop mode — no login screen, and the warehouse is already
registered from `db/pgadmin/servers.json`. It connects as `postgres:5432`
(the compose service name), not `localhost:5434`, because it lives inside the
network. Anyone who can reach port 5050 gets the database browser, so on a
publicly reachable host either bind it to `127.0.0.1:5050:80` or set both
`PGADMIN_CONFIG_SERVER_MODE` and `PGADMIN_CONFIG_MASTER_PASSWORD_REQUIRED` to
`"True"` to require the `PGADMIN_EMAIL` / `PGADMIN_PASSWORD` login.

From another machine on the LAN, swap `localhost` for the host's IP.

---

## Fresh start: build the warehouse from nothing

The real end-to-end test — proves the pipeline works on a machine that has no
data, rather than proving a dump restores.

**Wipe and start empty.** `RESTORE_DUMPS=false` makes the init script ignore
`db/dumps/` so you do not have to move your dump out of the way:

```powershell
docker compose down -v            # DELETES the pgdata volume
$env:RESTORE_DUMPS = "false"
docker compose up -d
```

**Create the schemas and load reference data:**

```powershell
# ref / ops / staging / ai — alembic owns these
docker compose exec ingestion alembic upgrade head

# populate the 13 ref.* tables from seeds/*.csv (companies, line_items,
# column_aliases, classification_keywords, survey_questions, ...)
docker compose exec ingestion python -m src.extraction.cli seed-ref
```

`extract-cli init-db` creates the same tables directly from the SQLAlchemy
models. Use `alembic upgrade head` instead — it also stamps the version table,
so later migrations apply cleanly.

**Fetch source documents** (`data/` is gitignored, so a fresh clone has none):

```powershell
docker compose exec ingestion python run_scraper.py --source cmf            # dry run first
docker compose exec ingestion python run_scraper.py --source cmf --company STAR --year 2022-2023 --download
```

Start with one company and a narrow year range — a full CMF pull is hours of
downloads and OCR. Enough to prove the chain works.

**Run the extraction chain:**

```powershell
docker compose exec ingestion python -m src.extraction.cli discover
docker compose exec ingestion python -m src.extraction.cli bilan-extract
docker compose exec ingestion python -m src.extraction.cli load-staging
docker compose exec ingestion python -m src.extraction.cli validate-staging
```

**Build the analytics layers** — this is what the dashboard reads:

```powershell
docker compose exec ingestion sh -c "cd dbt && dbt build"
```

**Check the result end to end:**

```powershell
docker compose exec postgres psql -U postgres -d fs_market_intelligence -c "\dt marts.*"
curl http://localhost:8000/api/insurance/companies
```

Then open <http://localhost:8080> — if the dashboard renders numbers, every
layer worked on a machine that started with an empty database.

**Back to your real data:**

```powershell
docker compose down -v
Remove-Item Env:\RESTORE_DUMPS
docker compose up -d              # restores db/dumps/*.dump again
```

> `RESTORE_DUMPS` is only read when the `pgdata` volume is created. Flipping it
> on a database that already exists does nothing — you must `down -v` first.

---

## Running the pipeline

The ingestion container has the full toolchain; run anything inside it:

```powershell
docker compose exec ingestion python run_scraper.py --source cmf --download
docker compose exec ingestion python -m src.extraction.cli --help
docker compose exec ingestion alembic upgrade head
docker compose exec ingestion sh -c "cd dbt && dbt build"
```

`docker compose exec` uses the running container; `docker compose run --rm`
starts a throwaway one (works even when the service is stopped).

Scraped PDFs and generated output are **bind-mounted from the host**, not stored
in the image — `data/`, `output/`, `output_docling/`, `cga_output/`, `logs/`.
Whatever the pipeline downloads appears in those folders on the host and
survives rebuilds. That is also why the ~2 GB `data/` folder never enters the
build context.

---

## Everyday commands

```powershell
docker compose ps                     # what is running
docker compose logs -f backend        # follow one service
docker compose up -d --build backend  # rebuild one service after a code change
docker compose down                   # stop (database volume kept)
docker compose down -v                # stop AND DELETE the database volume
docker compose exec postgres psql -U postgres -d fs_market_intelligence
```

Code changes need a rebuild — source is copied into the images, not mounted.

---

## Do I have to delete the `.git` folders?

**No — keep them.** They are two different GitHub repositories with different
owners:

- `fs_market_intelligence_` → `Eemnaarfaoui/FS_MARKET_INTELLIGENCE___`
- `Market-intelligence` → `Iamghaith321/Market-intelligence`

Deleting `.git` would throw away all history and both remotes, and you would
lose the ability to `git pull` updates on the deployment machine — which is
exactly how you will ship changes to it.

The layout above keeps each Dockerfile **inside** the project it builds, so each
repo stays independently buildable and each team keeps owning its own file. Only
`docker-compose.yml`, `.env` and `db/` are new files at the parent level.

This parent folder is a third repo that holds the deployment files and pulls in
both projects as **git submodules**. One clone gets you everything, while each
project keeps its own history, its own remote, and its own owner.

```powershell
# clone the whole platform in one command
git clone --recurse-submodules https://github.com/<you>/<deploy-repo>.git

# if you already cloned without the flag
git submodule update --init --recursive
```

A submodule records a specific **commit** of each project, not a branch. So a
fresh clone gets exactly the two commits that were pinned — reproducible, but it
means anything you have not pushed to a project's own remote will not be there.

```powershell
# pull the latest commit of each project and re-pin them
git submodule update --remote --merge
git add fs_market_intelligence_ Market-intelligence
git commit -m "Bump submodules"
git push
```

What you should **not** do is merge everything into one repo by deleting the
`.git` folders — that discards both histories and breaks the other owner's repo.

---

## Notes / gotchas

- **Postgres version.** The container image must be **>= the server that made
  the dump**. This dev machine runs PostgreSQL 17, so compose pins `postgres:17`
  — restoring a v17 dump with v16's `pg_restore` fails with an unsupported
  archive-version error. Check yours with `pg_dump --version` before changing it.
- **Ports.** Postgres maps to host **5434**, not 5433, so it does not clash with
  a PostgreSQL already installed on your dev machine. Change
  `POSTGRES_HOST_PORT` in `.env` if you prefer. Containers always talk to 5432.
- **`.env` files are not baked into the images.** Each project's `.env` is
  excluded by `.dockerignore`; compose injects the values. Environment variables
  take priority over `.env` in pydantic-settings, so nothing stale leaks in.
- **Windows-only paths are overridden.** `config/settings.py` defaults
  `tesseract_cmd` / `poppler_path` to `C:\Program Files\...`; the ingestion image
  sets `TESSERACT_CMD=/usr/bin/tesseract` and `POPPLER_PATH=/usr/bin`.
- **dbt profile.** `dbt/profiles.yml` is gitignored and hardcodes
  `localhost:5433`, so the image ships `docker/dbt/profiles.yml`
  (`DBT_PROFILES_DIR=/app/docker/dbt`) driven entirely by env vars. Run
  `dbt deps` once inside the container — `dbt_packages/` is not in the image.
- **Banks endpoints.** `backend/database.py` falls back to a database literally
  named `FS B` when `DB_BANKS_NAME` is unset. Compose sets it to `DB_NAME` so
  `/api/banks/*` hits the same warehouse. If that data really lives in a
  separate database, add a second dump and a `createdb` step.
- **The ingestion image is slimmed on purpose.** `requirements.txt` lists
  `paddlepaddle`, `paddleocr`, `selenium`, `playwright` and `webdriver-manager`,
  but no module in `src/` imports any of them — the CMF/FTUSA/CGA scrapers are
  pure `requests` + BeautifulSoup, and `src/ocr/ocr_engine.py` is Tesseract-only.
  `SLIM_DEPS=true` (the default) drops them: ~3 GB and most of the build time.
  Set `SLIM_DEPS=false` in `.env` to install `requirements.txt` verbatim.
- **docling / torch are excluded by default** (~3 GB). Only
  `extract-cli docling-export` needs them: set `WITH_DOCLING=true` in `.env` and
  rebuild. Its model downloads land in the `model_cache` volume, so they are
  fetched once rather than on every restart.
- **Python 3.12 in the images**, not the 3.13 of your local venv: paddlepaddle
  publishes reliable cp312 Linux wheels. No 3.13-only syntax is used.
- **Rotate `NANONETS_API_KEY`.** Your `.env` still carries the key that was
  committed to git history (there is a TODO about it in the file). Rotate it
  before this reaches another machine.
