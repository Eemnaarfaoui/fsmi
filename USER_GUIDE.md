# FS Market Intelligence — user guide

For the financial consultant using the platform. What it contains, how to open
it, and how to carry out the analyses it was built for.

The companion document, [DOCKER_DEPLOYMENT.md](DOCKER_DEPLOYMENT.md), covers
installation and infrastructure. This one covers **using** the platform.

- [1. What this platform is](#1-what-this-platform-is)
- [2. Starting your day](#2-starting-your-day)
- [3. Map of the dashboard](#3-map-of-the-dashboard)
- [4. Use cases](#4-use-cases)
- [5. Keeping the data current](#5-keeping-the-data-current)
- [6. Command reference](#6-command-reference)
- [7. When something looks wrong](#7-when-something-looks-wrong)
- [8. Glossary](#8-glossary)

---

## 1. What this platform is

A market intelligence platform for the Tunisian financial services sector,
covering **insurance** and **banking**. It replaces the manual work of opening
dozens of PDF annual reports and retyping figures into Excel.

Two halves:

**The ingestion layer** downloads published financial statements, reads the
numbers out of them (including scanned pages, via OCR), validates them, and loads
them into a PostgreSQL warehouse.

**The consumption layer** is the dashboard you work in — market sizing, company
profiles, peer comparison, geographic footprint, survey insights, regulatory
watch and press monitoring, all reading from that warehouse.

### Where the numbers come from

| Source | What it provides |
|---|---|
| **CMF** (Conseil du Marché Financier) | annual financial statements of listed insurers — balance sheet (`bilan`) and annexes |
| **FTUSA** (Fédération Tunisienne des Sociétés d'Assurances) | sector-level annual reports |
| **CGA** (Comité Général des Assurances) | geographic distribution of agencies |
| **Client survey** | customer-experience responses, retail and corporate |
| **Atlas Magazine and regulatory sources** | press articles and regulatory texts, scraped live |

Everything traces back to a published document. When a figure looks surprising,
it can be followed back to the page of the PDF it came from — see
[Use case 11](#use-case-11-trace-a-figure-back-to-its-source-document).

### What it is not

- Not real-time. Financial figures move when a new annual report is published and
  the pipeline is run. News and regulatory feeds are the exception — they are
  scraped live on request.
- Not audited. Figures are machine-extracted and validated by rule, then reviewed
  by a human in the QA tool. Treat a `warning` or `error` flag as a signal to
  check the source before quoting the number to a client.
- Not access-controlled. The login screen accepts **any** credentials — it is a
  placeholder, not a security gate. Anyone who can reach the URL can see
  everything.

---

## 2. Starting your day

If someone else hosts the platform, you need nothing but a browser:

```
http://<host-machine-ip>:8080
```

If it runs on your own machine, start it first — open PowerShell:

```powershell
cd c:\Users\USER\Desktop\Fs_Market_Intel_Plat
docker compose up -d
```

Then open <http://localhost:8080>. That is the only command needed for normal
use; it is safe to run repeatedly.

The login screen takes any email and password. The interface is in **French**.

Useful addresses:

| | |
|---|---|
| **Dashboard** | <http://localhost:8080> |
| API (for exports and Excel) | <http://localhost:8000/docs> |
| Data quality tool (Streamlit) | <http://localhost:8501> |
| Database browser (pgAdmin) | <http://localhost:5050> |

The last two are for data work, not analysis. You can ignore them unless a
figure looks wrong or you own the data refresh.

---

## 3. Map of the dashboard

| Where | URL | What you get |
|---|---|---|
| Home | `/` | entry point and headline indicators |
| Guide | `/guide` | in-app help |
| **Insurance** | | |
| Market | `/insurance/market/general` | market sizing and evolution |
| — sector tab | `/insurance/market/sector` | breakdown by branch (auto, santé, vie…) |
| — agencies tab | `/insurance/market/agencies` | geographic distribution |
| Companies | `/insurance/companies` | list of insurers; click through to one |
| Company detail | `/insurance/companies/<id>/profile` | tabs: profile, performance, solvency |
| Comparison | `/insurance/comparison` | several insurers side by side |
| **Segmentation** | `/insurance/segmentation` | **the customer-experience survey results, insurance side** |
| News | `/insurance/news` | press articles, scraped live |
| Regulatory | `/insurance/regulatory` | regulatory watch |
| **Banking** | | |
| Banks | `/banks` | list of banks |
| Bank detail | `/banks/<id>/profile` | tabs: profile, performance, solvency |
| **Cross-sector** | | |
| Market overview | `/market/general` | all financial services |
| Comparison | `/comparison` | cross-sector comparison |
| **Segmentation** | `/segmentation` | **the same survey results, banking side** |

"Segmentation" in the menu is where the survey lives — both segmentation routes
render the survey insights page, one filtered to insurance and one to banking.
There is no separately labelled "Survey" entry.

On insurance pages only, a **chat widget** sits in the corner of the layout for
questions in plain French — see [use case 9](#use-case-9-ask-a-question-in-plain-language).

Company and bank pages use short identifiers in the URL — `star`, `comar`,
`biat`, `amen`, `uib`. You normally arrive by clicking from the list rather than
typing them.

---

## 4. Use cases

### Use case 1: Brief yourself on one insurer

*"I have a meeting about STAR tomorrow."*

1. Go to **Insurance → Companies** (`/insurance/companies`)
2. Click **STAR**
3. Read the three tabs:
   - **Profile** — identity, branches written, positioning
   - **Performance** — premiums, results, evolution over the available years
   - **Solvency** — balance-sheet strength

The written commentary on these pages is generated from the figures themselves
(`/api/insurance/narratives/company`), so it always matches what the charts show.
It is a drafting aid — read it, don't paste it into a client deliverable unchecked.

Check the years covered before drawing a trend. If the latest annual report has
not been ingested yet, the most recent year will be missing — see
[section 5](#5-keeping-the-data-current).

### Use case 2: Compare several insurers

*"How does COMAR sit against its three closest peers?"*

1. Go to **Insurance → Comparison** (`/insurance/comparison`)
2. Select the companies you want
3. Pick the year and the indicators

Backed by `/api/insurance/companies/compare`, with commentary from
`/api/insurance/narratives/compare`.

For a like-for-like read, watch two things: whether every company has data for the
year you chose (a missing year reads as a collapse, not a gap), and whether you
are mixing **takaful** and conventional insurers — their statement structures
differ, and some line items have no equivalent.

### Use case 3: Size the market and show its evolution

*"What is the Tunisian insurance market worth, and how fast is it growing?"*

1. Go to **Insurance → Market** (`/insurance/market/general`)
2. Use the **sector** tab for the split by branch — auto, santé, vie, transport…
3. Use the year selector for the period

Fed by `/api/insurance/market/profil` and `/api/market/sector`. The FTUSA
sector reports are the source, so this is the market as the federation publishes
it — not the sum of the individual companies in the warehouse, which may cover
fewer insurers.

### Use case 4: Map the geographic footprint

*"Where is the market under-served? Which governorates are saturated?"*

1. Go to **Insurance → Market → Agencies** (`/insurance/market/agencies`)

Agency counts by governorate come from CGA annual reports
(`/api/insurance/market/agencies`), rendered on a map of Tunisia. Useful for
distribution strategy and network expansion work — read it against population
or GDP per governorate rather than in absolute terms.

### Use case 5: Analyse a bank

*"Prepare a solvency view on BIAT."*

1. Go to **Banks** (`/banks`)
2. Click **BIAT**
3. Tabs: **Profile**, **Performance**, **Solvency**

One thing to keep in mind: banking figures are extracted from annual report PDFs
and are held **in thousands of TND**. The dashboard converts them, but if you pull
raw numbers from the API or the database yourself, divide by 1 000 for millions
and 1 000 000 for billions.

A given financial year appears in several reports as a comparative column. The
platform keeps the value from the most recent report, which is the right choice —
it reflects any restatement.

### Use case 6: Use the customer-experience survey

*"What do clients say about service quality, and who leads on it?"*

1. Go to **Segmentation** — `/insurance/segmentation` for insurers,
   `/segmentation` for banks
2. Filter by company

The survey is not under a menu entry called "Survey" — it is what the
**Segmentation** pages show.

Backed by `/api/survey/companies`, `/api/survey/company/{id}` and
`/api/survey/sample`. Always check the sample size before quoting a percentage —
`/api/survey/sample` exists precisely so you can state the base. A ranking built
on twenty respondents is a conversation starter, not a finding.

### Use case 7: Keep a regulatory watch

*"Has anything changed in insurance regulation this month?"*

1. Go to **Insurance → Regulatory** (`/insurance/regulatory`)
2. Read the summary, then open individual texts

This feed is scraped live rather than stored, so it reflects the source at the
moment you load the page. There is a refresh endpoint
(`/api/insurance/regulatory/refresh`) if the page looks stale.

PDFs open through `/api/insurance/pdf-proxy`, so regulatory documents display in
the browser instead of downloading.

### Use case 8: Monitor the press

*"Any news on Maghrebia's half-year results?"*

1. Go to **Insurance → News** (`/insurance/news`)
2. Filter by company or category

Articles come from Atlas Magazine and similar sources, with title, date, category,
company and summary. Each links out to the original article — cite that, not the
platform.

### Use case 9: Ask a question in plain language

A chat widget sits in the corner of every **insurance** page — it is part of the
dashboard layout, so it follows you across the insurance section. It is not shown
on banking or cross-sector pages.

Ask in French: *"quels assureurs ont le plus progressé en 2024 ?"* It reads the
same warehouse the charts do (`/api/insurance/chat`).

Use it for orientation — finding which page to open, or which company to look at
— then confirm the answer on that page. A generated sentence is not a source, and
it is not what you cite to a client.

### Use case 10: Build a client deliverable

Nothing exports to PowerPoint directly. What works in practice:

- **Charts** — screenshot from the dashboard. Note the year and source in your
  caption; the underlying report year is what your client will ask about.
- **Tables and figures** — pull them from the API as JSON and paste into Excel:

```powershell
curl "http://localhost:8000/api/insurance/companies" -o companies.json
```

  Or browse <http://localhost:8000/docs>, run an endpoint with *Try it out*, and
  copy the response.

- **A precise extract** — query the warehouse directly. Open pgAdmin at
  <http://localhost:5050>, use the *Query Tool*, and export the result as CSV:

```sql
-- one row per company for a year: premiums, claims, expenses, ratios
SELECT company_name, primes_emises, charge_sinistres,
       ratio_sinistralite, ratio_frais, ratio_combine, resultat_net
FROM marts.profile_entreprise
WHERE niveau = 'societe' AND fiscal_year = 2024
ORDER BY primes_emises DESC;
```

  The `marts` schema is the analysis-ready layer. The tables to use are
  `profile_entreprise` (premiums, claims, ratios — always filter on `niveau`),
  `profile_bilan` (assets, liabilities, equity), `mart_marche_annuel` (market
  totals by year), `mart_bilan_structure` (balance-sheet detail) and
  `mart_agences_geo` (agency counts by governorate).

  Full column-by-column reference, including how each figure is calculated, in
  [MARTS_REFERENCE.md](MARTS_REFERENCE.md). Three traps worth knowing before you
  quote anything from SQL: always filter `profile_entreprise` on `niveau` or you
  count the same money three times; always add
  `is_total_row = FALSE AND is_aggregate = FALSE` to `mart_agences_geo` or you
  double every count; and never average a ratio across companies — sum the
  components and re-divide.

Always state the fiscal year and the source (CMF / FTUSA / CGA) on anything that
leaves your desk.

### Use case 11: Trace a figure back to its source document

*"The client disputes a number. Where did it come from?"*

1. Open the QA tool at <http://localhost:8501>
2. Use the **Detail** page to find the company, year and line item
3. It shows the extracted cell, its validation status and the source file

The source PDFs are on the host machine, in
`fs_market_intelligence_\data\raw-reports-cmf\`, named
`<COMPANY>_EF_<YEAR>.pdf`. Open the file and check the figure against the printed
statement.

This is the single most valuable habit when working with machine-extracted data:
before defending a number in front of a client, confirm it against the page.

### Use case 12: A figure looks wrong

1. Check the validation flag in the QA tool (<http://localhost:8501>) — the
   **Audit** and **Detail** pages show `ok` / `warning` / `error` per cell
2. Compare against the source PDF ([use case 11](#use-case-11-trace-a-figure-back-to-its-source-document))
3. Then classify it:

| What you see | What it means | What to do |
|---|---|---|
| Cell is empty, PDF has a value | extraction missed it | reload that slice, or fill it in the QA tool |
| Value in the wrong column | OCR mislabelled a header | `remap-column`, below |
| Whole section empty | that PDF is a scan needing OCR | re-run extraction for it |
| Value differs from the PDF | genuine extraction error | flag it to whoever owns the pipeline |

Wrong column label — a frequent one on the wide annexe 13/14 tables:

```powershell
docker compose exec ingestion python -m src.extraction.cli remap-column --company STAR --year 2022 --section annexe_13 --list
docker compose exec ingestion python -m src.extraction.cli remap-column --company STAR --year 2022 --section annexe_13 --from divers__2 --to transport
```

The QA tool's **Detail** page has the same function behind a *Fix column labels*
control, if you prefer clicking.

Note this is a post-load correction: reloading that company-year re-inserts the
original label and your fix is lost.

### Use case 13: A new annual report has been published

*"CMF has just posted the 2025 statements. Get them into the platform."*

Run these in order, in PowerShell, from the deployment folder. Substitute the
company and year:

```powershell
cd c:\Users\USER\Desktop\Fs_Market_Intel_Plat

# 1. see what is available without downloading
docker compose exec ingestion python run_scraper.py --source cmf

# 2. download the new report
docker compose exec ingestion python run_scraper.py --source cmf --company STAR --year 2025 --download

# 3. register it
docker compose exec ingestion python -m src.extraction.cli discover

# 4. read the balance sheet
docker compose exec ingestion python -m src.extraction.cli bilan-extract --company STAR --year 2025

# 5. read the annexe tables
docker compose exec ingestion python -m src.extraction.cli annexes-extract --company STAR --year 2025

# 6. load into the warehouse
docker compose exec ingestion python -m src.extraction.cli load-staging --company STAR --year 2025

# 7. validate and score
docker compose exec ingestion python -m src.extraction.cli validate-staging --company STAR --year 2025 --rescore

# 8. rebuild the analysis layer — the dashboard reads this
docker compose exec ingestion sh -c "cd dbt && dbt build"
```

Then reload the dashboard. The new year appears in the selectors.

Steps 4 and 5 are the slow ones — OCR on a scanned report can take several
minutes per document. Step 6 is safe to repeat: it deletes and re-inserts each
`(company, year, section)`, so it never duplicates.

Check the result in the QA tool before telling anyone the data is ready.

### Use case 14: Quarterly or annual refresh of everything

```powershell
# back up first — this is a large change
New-Item -ItemType Directory -Force db\backups
.\db\dump-local-db.ps1 -OutFile "db\backups\fsmi-$(Get-Date -Format yyyy-MM-dd).dump"

# scrape everything new across all sources
docker compose exec -d ingestion sh -c "python run_scraper.py --source cmf --download > /app/logs/scrape.log 2>&1"
Get-Content fs_market_intelligence_\logs\scrape.log -Wait     # Ctrl+C to stop watching

docker compose exec ingestion python run_scraper.py --source ftusa --download
docker compose exec ingestion python run_scraper.py --source cga --download

# process
docker compose exec ingestion python -m src.extraction.cli discover
docker compose exec ingestion python -m src.extraction.cli bilan-extract
docker compose exec ingestion python -m src.extraction.cli annexes-extract
docker compose exec ingestion python -m src.extraction.cli load-staging

# sector data
docker compose exec ingestion python -m src.extraction.cli ftusa-extract
docker compose exec ingestion python -m src.extraction.cli cga-extract
docker compose exec ingestion python -m src.extraction.cli load-sector
docker compose exec ingestion python -m src.extraction.cli validate-sector

# audit, validate, rebuild
docker compose exec ingestion python -m src.extraction.cli audit-completeness
docker compose exec ingestion python -m src.extraction.cli validate-staging --rescore
docker compose exec ingestion sh -c "cd dbt && dbt build"
docker compose exec ingestion python -m src.extraction.cli ai-run
```

Allow a few hours, most of it downloading and OCR. `-d` detaches so closing the
terminal does not kill the job.

### Use case 15: New survey results

```powershell
# put the workbook where the container can see it, then
docker compose exec ingestion python -m src.extraction.cli load-survey
docker compose exec ingestion sh -c "cd dbt && dbt build"
```

The loader reads the CX survey workbook (retail and corporate) into
`staging.survey_respondent` and `staging.survey_response`. Place the file under
`fs_market_intelligence_\data\raw-reports-survey\` on the host — that folder is
visible inside the container.

---

## 5. Keeping the data current

| Data | Refreshes when | Who |
|---|---|---|
| News, regulatory | every page load — scraped live | nobody |
| Company financials | a new annual report is ingested | pipeline owner |
| Sector figures (FTUSA) | annually, on publication | pipeline owner |
| Agency map (CGA) | annually, on publication | pipeline owner |
| Survey | a new workbook is loaded | pipeline owner |

If you only use the dashboard, you never run a command — but you should know
**how current the data is** before quoting it. The year selectors tell you: the
latest year offered is the latest year ingested.

A suggested rhythm for whoever owns the pipeline:

- **Weekly** — check CMF for new filings: `run_scraper.py --source cmf` (dry run)
- **On publication** — ingest that company-year ([use case 13](#use-case-13-a-new-annual-report-has-been-published))
- **Quarterly** — full refresh ([use case 14](#use-case-14-quarterly-or-annual-refresh-of-everything))
- **Before anything risky** — take a backup

---

## 6. Command reference

Everything runs from `c:\Users\USER\Desktop\Fs_Market_Intel_Plat` in
**PowerShell** (not cmd.exe).

### Running the platform

```powershell
docker compose up -d              # start
docker compose ps                 # what is running
docker compose down               # stop; data kept
docker compose logs -f backend    # watch a service
```

### Data refresh

```powershell
# scraping
docker compose exec ingestion python run_scraper.py --source cmf            # dry run
docker compose exec ingestion python run_scraper.py --source cmf --download
docker compose exec ingestion python run_scraper.py --source ftusa --download
docker compose exec ingestion python run_scraper.py --source cga --download

# extraction
docker compose exec ingestion python -m src.extraction.cli discover
docker compose exec ingestion python -m src.extraction.cli bilan-extract
docker compose exec ingestion python -m src.extraction.cli annexes-extract
docker compose exec ingestion python -m src.extraction.cli load-staging
docker compose exec ingestion python -m src.extraction.cli audit-completeness
docker compose exec ingestion python -m src.extraction.cli validate-staging --rescore

# analysis layer
docker compose exec ingestion sh -c "cd dbt && dbt build"
docker compose exec ingestion python -m src.extraction.cli ai-run
```

Most extraction commands accept `--company <CODE>` and `--year 2024` or
`--year 2022-2024`. Add `--help` to any of them:

```powershell
docker compose exec ingestion python -m src.extraction.cli load-staging --help
```

### Backup

```powershell
.\db\dump-local-db.ps1 -OutFile "db\backups\fsmi-$(Get-Date -Format yyyy-MM-dd).dump"
```

---

## 7. When something looks wrong

**The dashboard will not open.** Is the platform running?

```powershell
docker compose ps
docker compose up -d
```

**Pages load but the charts are empty.** The analysis layer has not been built:

```powershell
docker compose exec ingestion sh -c "cd dbt && dbt build"
```

**Your changes or new data do not appear.** The browser is caching. Press
**Ctrl+Shift+R**, or open the page in an incognito window.

**The latest year is missing.** That report has not been ingested — see
[use case 13](#use-case-13-a-new-annual-report-has-been-published).

**One company shows nothing.** Its report may have failed extraction. Check the
QA tool's **Audit** page at <http://localhost:8501>.

**A figure is wrong.** [Use case 12](#use-case-12-a-figure-looks-wrong).

**Something else.** Collect this before asking for help — it usually contains the
answer:

```powershell
docker compose ps
docker compose logs --tail 30 backend
docker compose logs --tail 30 frontend
```

---

## 8. Glossary

| Term | Meaning |
|---|---|
| **Bilan** | balance sheet — `actif` (assets) and `passif` (liabilities) |
| **Annexes** | the detailed schedules behind the balance sheet; annexe 12–15 carry the branch-level detail |
| **Branche** | line of business — auto, santé, vie, transport, incendie… |
| **Takaful** | Islamic insurance. Different statement structure; some conventional line items have no equivalent |
| **CMF** | Conseil du Marché Financier — publishes listed companies' financial statements |
| **FTUSA** | the Tunisian insurance federation — publishes sector aggregates |
| **CGA** | Comité Général des Assurances — the supervisor; source of the agency map |
| **TND** | Tunisian dinar. Banking figures are stored in **thousands** of TND |
| **Exercice / fiscal year** | the financial year a figure belongs to |
| **Staging** | machine-extracted figures, before validation and modelling |
| **DWH / marts** | the cleaned, analysis-ready layers the dashboard reads |
| **OCR** | reading text from a scanned page. Used when a PDF is an image rather than text |
| **Nanonets** | the external vision service used as a fallback on annexe pages the main extractor cannot read |
| **dbt** | the tool that transforms staging data into the `dwh` and `marts` layers |

---

## A note on quoting these figures

Every number here was machine-read from a published PDF, then rule-validated.
That is a large improvement on retyping by hand, and it is not the same as an
audited figure.

Before a number goes into a client deliverable:

1. Check its validation flag in the QA tool
2. Confirm it against the source PDF
3. State the fiscal year and the source

The platform's job is to get you to the right page of the right document in
seconds instead of hours. The judgement stays yours.
