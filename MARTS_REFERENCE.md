# `marts` schema — data dictionary

Every object in `marts`, its grain, its columns, and how each figure is derived.
Row counts are from the current warehouse.

Sourced from the dbt model SQL in
[`fs_market_intelligence_/dbt/models/marts/`](fs_market_intelligence_/dbt/models/marts/)
and from the live database.

- [Who reads `marts`](#who-reads-marts)
- [What is in there](#what-is-in-there)
- [Calculation rules that apply throughout](#calculation-rules-that-apply-throughout)
- [`profile_entreprise`](#profile_entreprise--the-core-model)
- [`profile_bilan`](#profile_bilan)
- [`mart_marche_annuel`](#mart_marche_annuel)
- [`mart_bilan_structure`](#mart_bilan_structure)
- [`mart_agences_geo`](#mart_agences_geo)
- [`vw_insurance_analytics`](#vw_insurance_analytics)
- [Survey models](#survey-models)
- [Passthrough dimensions](#passthrough-dimensions)
- [The legacy layer](#the-legacy-layer-not-dbt-managed)
- [Statement views `v_*`](#statement-views-v_)
- [Verifying and refreshing](#verifying-and-refreshing)

---

## Who reads `marts`

Worth knowing before you build anything on it: **the React dashboard and its API
do not read `marts` at all.** The FastAPI backend queries `dwh` directly —
`dwh.fct_bilan`, `dwh.fct_branches`, `dwh.fct_sector_financial`,
`dwh.fct_sector_geo`, `dwh.fct_survey_response` and the `dwh.dim_*` tables.

`marts` exists for two other consumers:

| Consumer | Reads |
|---|---|
| **The AI engine** (`src/ai/*.py` → `ai-run`) | `vw_insurance_analytics`, and only that |
| **Power BI** | `profile_entreprise`, `profile_bilan`, `mart_marche_annuel`, `mart_bilan_structure`, `mart_agences_geo` — the models' comments reference `POWERBI_VIZ_PLAN.md` throughout |

The design principle across these models: **the consumer filters, it never does
arithmetic.** Ratios and aggregates are precomputed at each grain because they are
not additive — see [below](#ratios-are-not-additive).

---

## What is in there

24 objects in three families.

### dbt-managed — rebuilt by `dbt build`

| Object | Type | Rows | Grain |
|---|---|---|---|
| `profile_entreprise` | table | 1 144 | company × year × level (3 levels) |
| `profile_bilan` | view | 161 | company × year |
| `mart_marche_annuel` | view | 18 | year × branch type |
| `mart_bilan_structure` | view | 36 218 | company × year × section × item |
| `mart_agences_geo` | view | 3 068 | company × year × region |
| `vw_insurance_analytics` | view | 142 | company × year |
| `fct_enquete_reponse` | view | 8 515 | respondent × question |
| `dim_entreprise` | view | 24 | company |
| `dim_enquete_repondant` | view | — | respondent |
| `dim_annee` | view | — | year |

### Legacy — **not** dbt-managed

| Object | Rows |
|---|---|
| `mart_company_bilan` | 10 075 |
| `kpi_company_indicators` | 2 421 |
| `kpi_sp_company` | 192 |
| `mart_company_financials` | 162 |
| `kpi_company_technical` | 142 |
| `mart_company_branches` | 1 058 |

These have data, but **nothing rebuilds them**. They are not dbt models and not
managed by alembic — they exist in this database only because they arrived in the
dump. Two consequences:

- They go stale. After a `dbt build` the dbt models reflect new data and these do not.
- **They will not exist on a from-scratch build.** Deploy to a machine with an
  empty database, run `alembic upgrade head` + `dbt build`, and these six tables
  are simply absent.

Use the dbt models for anything new. See [the legacy layer](#the-legacy-layer-not-dbt-managed).

### Statement views — `v_*`, **dead**

`v_actif_standard`, `v_actif_takaful`, `v_passif_standard`, `v_passif_takaful`,
`v_annexe_12`…`v_annexe_15` — eight views over `clean.statement_line`, the tail of
the abandoned `bronze` chain. They return frozen data.
See [below](#statement-views-v_).

---

## Calculation rules that apply throughout

Five rules govern the numbers. They explain most of what looks odd in the SQL.

### Printed total, else sum of children — never both

Source statements are inconsistent: some print a subtotal line, others print only
the sub-lines that make it up. Summing blindly double-counts; taking only the
printed line loses data.

Both places this matters use `coalesce`, which takes the printed figure when it
exists and falls back to the sum otherwise:

```sql
coalesce(
    sum(value_tnd) filter (where line_measure = 'charge_sinistres'),   -- printed line
    sum(value_tnd) filter (where sub_measure  = 'charge_sinistres')    -- else its children
) as charge_sinistres
```

The same pattern consolidates annexes: printed `TOTAL` column first, sum of
detail branches as fallback.

### Ratios are not additive

You cannot average `ratio_sinistralite` across companies to get a market ratio.
Every aggregate re-divides summed components at its own grain:

```sql
abs(sum(charge_sinistres)) / nullif(abs(sum(primes_emises)), 0) as ratio_sinistralite
```

This is why `profile_entreprise` precomputes three levels and
`mart_marche_annuel` exists at all — so no consumer is tempted to average a ratio.

### `abs()` on both sides of every ratio

Sign conventions for charges are inconsistent between source statements — some
print claims positive, some negative. Without `abs()`, cross-company comparison
mixes conventions. The consequences were observed and are documented in
`vw_insurance_analytics.sql`: a negative market-average claims figure, and
forecast MAPE in the tens of thousands of percent.

### `nullif(..., 0)` on every denominator

Division by zero yields `NULL`, not an error. A `NULL` ratio means "not
computable", not "zero".

### The AMI ≡ BNA duplicate

**AMI** and **BNA_Assurances** carry byte-identical annexe figures for
**2017–2023** — an upstream company-code mixup, unresolved.

Both keep their own rows, so neither disappears from the platform. But
`vw_insurance_analytics` flags AMI with `exclude_from_market_agg = true` so
market-wide aggregates can drop it. BNA was kept because an independent FTUSA
reconciliation matched its figures; AMI's did not.

> `mart_marche_annuel` does **not** yet apply this exclusion. Its own header says
> so. Market totals from that model double-count one real company for 2017–2023.

### Units

TND, exactly as printed in the source statements. No scaling is applied anywhere
in `marts`.

---

## `profile_entreprise` — the core model

**1 144 rows · materialized table · company × year × level**

The technical/P&L profile per company. Everything else on the insurance side
derives from it. One row carries both the measures and the ratios already
computed at the right scope.

Three levels in one table, selected with `niveau`:

| `niveau` | One row per | Notes |
|---|---|---|
| `societe` | company × year | the only level where `resultat_net` is populated |
| `type` | company × year × branch type | `vie` / `non_vie` / `credit` |
| `branche` | company × year × detail branch | auto, maladie, incendie… aggregate columns excluded |

**Always filter on `niveau`.** Without it you sum the same money three times.

### Columns

| Column | Type | Meaning |
|---|---|---|
| `company_key` | varchar | company code (`ref.company.file_code`) |
| `company_name` | varchar | |
| `sector` | varchar | `Takaful` / `Credit` / standard |
| `fiscal_year` | int | |
| `niveau` | text | `societe` / `type` / `branche` |
| `branche_type` | text | `vie` / `non_vie` / `credit` — `NULL` at `societe` |
| `branch_key` | varchar | detail branch code — only at `branche` |
| `branche` | text | branch label FR — only at `branche` |
| `primes_emises` | numeric | premiums written |
| `sinistres_frais_payes` | numeric | claims and expenses paid |
| `charge_sinistres` | numeric | claims charge |
| `charges_acq_gestion` | numeric | acquisition and management expenses |
| `resultat_technique` | numeric | technical result |
| `resultat_net` | numeric | net income — **`societe` only** |
| `ratio_sinistralite` | numeric | loss ratio |
| `ratio_frais` | numeric | expense ratio |
| `ratio_combine` | numeric | combined ratio |

### How the measures are built

From `dwh.fct_branches`, mapping annexe line-item codes to measures:

| Measure | Source item codes |
|---|---|
| `primes_emises` | `AX12_PRIMES`, `AX14_PRIMES`, `AX13_PRIMES_EMISES`, `AX15_PRIMES_EMISES` |
| `sinistres_frais_payes` | `AX12_PREST_PAYEES`, `AX13_SINISTRES_PAYES`, `AX15_PREST_FRAIS` |
| `charge_sinistres` | `AX12_CHG_PREST`, `AX13_CHG_SINISTRES`, `AX14_CHG_PREST`, `AX15_CHG_PREST` — printed line, else sum of children |
| `charges_acq_gestion` | `AX*_CHG_ACQ_GEST` — printed line only, no children exist in the taxonomy |
| `resultat_technique` | `AX*_RESULTAT` |
| `resultat_net` | balance sheet line `CP4` |

Annexe 14 has no "paid" line in the canon, so `sinistres_frais_payes` draws on
three annexes rather than four.

### How `branche_type` is assigned

```sql
case when sector = 'Credit'                    then 'credit'
     when section in ('annexe_12','annexe_14') then 'vie'
     else                                           'non_vie'
end
```

Annexes 12 and 14 are life; 13 and 15 are non-life. `credit` covers a whole
company's portfolio (COTUNACE), not a branch. The "Crédit et Caution" branch of a
generalist insurer stays in `non_vie` — reach it with
`branch_key = 'credit_caution'` at `niveau = 'branche'`.

### The aggregation chain

```
fct_branches
  → by_branch    branch × annexe, measures pivoted, charge_sinistres resolved
  → by_section   per annexe: printed TOTAL column, else sum of detail branches
  → by_type      sum the annexes belonging to each branch type
  → by_societe   sum the types
  → union all three levels, then compute ratios
```

`resultat_net` is joined in separately at the `societe` level: `fct_bilan` line
`CP4`, taking `semantic_key in ('amount_current','combine_current')` so both the
standard and Takaful-combined layouts resolve.

### Examples

```sql
-- company profile card
SELECT * FROM marts.profile_entreprise
WHERE niveau = 'societe' AND company_key = 'STAR' AND fiscal_year = 2024;

-- life vs non-life split for one company
SELECT branche_type, primes_emises, ratio_combine
FROM marts.profile_entreprise
WHERE niveau = 'type' AND company_key = 'STAR' AND fiscal_year = 2024;

-- branch drill-down
SELECT branche, primes_emises, resultat_technique
FROM marts.profile_entreprise
WHERE niveau = 'branche' AND company_key = 'STAR' AND fiscal_year = 2024
ORDER BY primes_emises DESC;
```

---

## `profile_bilan`

**161 rows · view · company × year**

The balance-sheet counterpart to `profile_entreprise`: three totals per
company-year.

| Column | Meaning |
|---|---|
| `company_key` | |
| `fiscal_year` | |
| `total_actif` | total assets |
| `total_passif` | total liabilities |
| `total_capitaux_propres` | total equity |

### How it avoids double counting

It deliberately does **not** sum `fct_bilan`. Some detail codes (`CP2`, `AC33`…)
print both a subtotal row and lettered sub-lines that collapse onto the same
`item_code` — summing would double-count them.

Instead it reads only three named top-level `hierarchy = 'total'` codes from
`seeds/line_items.csv`: `total_actif`, `total_passif`,
`total_cp_avant_affectation`.

Equity uses `total_cp_avant_affectation` — equity **after** folding in the current
year's net result, which is what "total equity" means at year-end.
`total_cp_avant_resultat` is the pre-result subtotal and is deliberately unused.

### The `semantic_key` subtlety

Balance sheets print current and previous year side by side, and the column
holding "this year" differs by side and by layout:

| Section | Statement type | `semantic_key` |
|---|---|---|
| actif | standard / credit | `amount_net_current` |
| actif | Takaful combined | `combine_current` |
| passif | standard / credit | `amount_current` |
| passif | Takaful combined | `combine_current` |

`item_code` already scopes each filter to its own section, so `combine_current`
appearing valid on both sides cannot cross-contaminate.

> Carried assumption: these three item codes are universal across
> `actif_standard`, `actif_takaful` and `actif_credit`. A future sector using
> different total codes would need them added to the filters.

---

## `mart_marche_annuel`

**18 rows · view · year × branch type**

Market totals, pre-aggregated so a BI tool does not re-sum ~24 companies on every
interaction.

| Column | Meaning |
|---|---|
| `fiscal_year` | |
| `branche_type` | `vie` / `non_vie` / `credit` |
| `primes_emises` | Σ across companies |
| `sinistres_frais_payes` | Σ |
| `charge_sinistres` | Σ |
| `charges_acq_gestion` | Σ |
| `resultat_technique` | Σ |
| `ratio_sinistralite` | recomputed from the sums |
| `ratio_frais` | recomputed from the sums |
| `ratio_combine` | recomputed from the sums |

Built by summing `profile_entreprise where niveau = 'type'` and re-dividing at
market grain — never by averaging company ratios.

> **Unfiltered for the AMI ≡ BNA duplicate.** 2017–2023 market totals
> double-count one company. The model's header names this as the natural place to
> centralise that exclusion once the upstream dedup lands.

---

## `mart_bilan_structure`

**36 218 rows · view · company × year × section × item**

Balance-sheet cells at detail grain, for structure charts and decomposition
trees. A thin projection of `fct_bilan` resolved through `dim_company`,
`dim_date` and `dim_line_item`.

| Column | Meaning |
|---|---|
| `company_key` | |
| `fiscal_year` | |
| `section` | `actif` / `passif` variant |
| `item_code` | line item code |
| `label_fr` | French label, from `dim_line_item` |
| `hierarchy` | level in the tree |
| `parent_item_code` | parent, for walking the hierarchy |
| `semantic_key` | which printed column this value came from |
| `value_tnd` | the figure |

**Filter on `semantic_key`** or you will mix the current and previous year, gross
and net. The convention: `amount_net_current` for actif, `amount_current` /
`combine_current` for passif.

Do **not** sum this to get a company total — that is the double-counting trap
`profile_bilan` exists to avoid. There is a warn-severity dbt test on this model
recording exactly that.

---

## `mart_agences_geo`

**3 068 rows · view · company × year × region**

CGA agency counts by geography. A projection of `fct_sector_geo` through its
dimensions.

| Column | Meaning |
|---|---|
| `company_key`, `company_name` | |
| `fiscal_year` | |
| `region_key` | governorate code |
| `region_label` | governorate name FR |
| `zone` | `dim_region.macro_region` — 4-bucket grouping from `seeds/regions.csv` |
| `is_aggregate` | `dim_region` grand-Tunis / overall TOTAL rows |
| `is_total_row` | the CGA sheet's own row-grain TOTAL marker |
| `agents_count` | number of agencies |

**Nothing is pre-filtered.** Both total markers flow through so the consumer
excludes them explicitly. The base filter for any count:

```sql
WHERE is_total_row = FALSE AND is_aggregate = FALSE
```

Omit it and you roughly double every figure.

---

## `vw_insurance_analytics`

**142 rows · view · company × year**

The single denormalized feed the AI engine reads for health scoring, benchmarking,
forecasting and narratives. A thin join of `profile_entreprise` (`niveau =
'societe'`), `profile_bilan` and `dim_entreprise` — deliberately not a rebuild
from raw facts, so it inherits their double-counting protections.

| Column | Source |
|---|---|
| `company_key` | |
| `company_name`, `sector`, `is_takaful` | `dim_entreprise` |
| `fiscal_year` | |
| `assets` | `profile_bilan.total_actif` |
| `liabilities` | `profile_bilan.total_passif` |
| `equity` | `profile_bilan.total_capitaux_propres` |
| `premiums` | `profile_entreprise.primes_emises` |
| `claims` | **`abs(charge_sinistres)`** |
| `net_income` | `profile_entreprise.resultat_net` |
| `exclude_from_market_agg` | `company_key = 'AMI'` |

`profile_bilan` is joined `left`, so a company with annexe data but no resolved
balance-sheet totals still appears, with `NULL` assets.

The `abs()` on claims is not cosmetic — see
[the abs rule](#abs-on-both-sides-of-every-ratio).

---

## Survey models

### `fct_enquete_reponse` — 8 515 rows · respondent × question

| Column | Meaning |
|---|---|
| `respondent_key` | |
| `respondent_type` | retail / corporate |
| `question_key` | |
| `question_label_fr` | |
| `category` | question grouping |
| `answer_text` | free-text or coded answer |
| `answer_numeric` | numeric answer where one exists |

### `dim_enquete_repondant` — respondent

| Column | Meaning |
|---|---|
| `respondent_key` | |
| `respondent_type` | retail / corporate |
| `segment` | |
| `region_key`, `region_label` | governorate |
| `zone` | macro region |

Always report the base count alongside any survey percentage.

---

## Passthrough dimensions

Thin renames of the `dwh` dimensions, so BI models join French-named columns.

**`dim_entreprise`** — 24 rows: `company_key`, `company_name`, `sector`,
`group_name`, `is_takaful`, `is_active`

**`dim_annee`** — `fiscal_year`, `period_end`

---

## The legacy layer (not dbt-managed)

Six populated tables that no pipeline step rebuilds. They predate the dbt marts
and cover overlapping ground. **Prefer the dbt models.**

Read them only to reproduce an existing figure, and never assume they reflect the
latest ingestion.

### `mart_company_financials` — 162 rows

`company_key`, `company_name`, `sector`, `is_takaful`, `fiscal_year`, `tier`,
`total_actif`, `capitaux_propres`, `cp_from_printed_line`, `resultat_net`,
`placements`, `provisions_techniques`, `roa`, `roe`, `resultat_net_n1`,
`total_actif_n1`, `roa_n1`, `roe_n1`, `delta_resultat_pct`

Carries ROA/ROE and prior-year comparatives that the dbt marts do not — the one
real functional gap between the two layers.

### `kpi_company_technical` — 142 rows

Technical KPIs pre-split by life/non-life: `primes_emises_vie|_nonvie|_total`,
`primes_acquises_nonvie`, `charges_prestations_*`, `charges_acq_gestion_*`,
`resultat_technique_*`, `ratio_sinistralite_vie|_nonvie`, `ratio_frais`,
`ratio_combine`, `part_marche_pct`, `rang_primes`

Roughly `profile_entreprise` at `niveau='type'` pivoted into columns, plus market
share and rank.

### `kpi_company_indicators` — 2 421 rows

Long-format indicators: `indicator`, `indicator_label`, `unit`, `value`,
`value_n1`, `delta_yoy`, `delta_yoy_pct`, `rank_desc`, `rank_asc`

### `kpi_sp_company` — 192 rows

Claims/premium ratio with reconciliation columns: `section`, `primes`, `charges`,
`sp_ratio`, `primes_scope`, `charges_scope`, `primes_source`, `charges_source`,
`ecart_primes_pct`, `ecart_charges_pct` — the `*_source` and `ecart_*` columns
record which scope each figure came from and how far the two disagreed.

### `mart_company_bilan` — 10 075 rows

Balance-sheet detail with presentation metadata `mart_bilan_structure` lacks:
`row_position`, `is_top_level`, `value_previous`, `value_brut`, `value_amort`,
`pct_of_section`, `tier`, `has_correction`, `has_injection`.

### `mart_company_branches` — 1 058 rows

Branch-level measures with extras: `famille`, `branch_category`,
`primes_acquises`, `produits_placements`, `sp_ratio`.

---

## Statement views `v_*`

Eight views that reshape `clean.statement_line` (joined to `ref.company` and
`ref.line_item`) into the **printed statement layout** — one row per line item,
one column per printed column.

| View | Covers |
|---|---|
| `v_actif_standard` / `v_actif_takaful` | assets, by layout |
| `v_passif_standard` / `v_passif_takaful` | liabilities, by layout |
| `v_annexe_12` … `v_annexe_15` | the four annexes |

They pivot with `max(...) filter (where column_semantic_key = ... and period = 'current')`,
producing columns such as `brut_n`, `amort_n`, `net_n`.

**Do not read from these.** They are the tail of a superseded pipeline:

```
bronze.*  (4 tables, ~59 000 rows)
  → clean.statement_line, clean.validation_result, clean.extraction
      → marts.v_actif_* / v_passif_* / v_annexe_*
```

Nothing writes to that chain — `src/extraction/cmf/load_bronze.py` and
`src/silver/validator.py`, which populated it, have been deleted — and nothing
reads it. The project README states it plainly: *"rien de vivant ne la lit"*.
`pages/Warehouse.py` already excludes `bronze` from its schema browser.

The views still return plausible-looking figures, frozen at the point the chain
was abandoned. That is precisely what makes them dangerous: they look like a
faithful rendering of the printed statement, and they are, of whatever the data
was two pipelines ago.

Only one of `clean`'s four tables is a live dbt model — `statement_tier`. The
other three belong to this dead chain.

To reproduce a statement as printed from **current** data, use
`mart_bilan_structure` (filtered on `semantic_key`) or query
`staging.financial_cell` directly.

---

## Verifying and refreshing

Rebuild the dbt models — this refreshes everything in the dbt-managed family and
nothing in the other two:

```powershell
docker compose exec ingestion sh -c "cd dbt && dbt build"
```

Then the AI layer, which reads `vw_insurance_analytics`:

```powershell
docker compose exec ingestion python -m src.extraction.cli ai-run
```

Check what exists and how much is in it:

```sql
SELECT table_name, table_type
FROM information_schema.tables
WHERE table_schema = 'marts' ORDER BY table_type, table_name;

SELECT count(*) FROM marts.profile_entreprise;
```

Confirm a level filter is doing what you expect:

```sql
SELECT niveau, count(*), sum(primes_emises)
FROM marts.profile_entreprise
WHERE fiscal_year = 2024
GROUP BY niveau;
```

The three `niveau` values should give roughly the same premium total. A large
divergence means an annexe consolidated through the fallback path rather than a
printed `TOTAL` — worth checking in the QA tool before quoting the figure.
