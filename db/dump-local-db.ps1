# Dumps the local development warehouse into db/dumps/ so that the first
# `docker compose up` restores it into the postgres container.
#
#   .\db\dump-local-db.ps1              # whole database — all 9 schemas
#   .\db\dump-local-db.ps1 -DashboardOnly
#
# By default this dumps EVERY schema: bronze, staging, ref, ops, ai, clean, dwh,
# marts, public. That is what you want whenever the target machine also runs the
# ingestion layer — dwh/marts are dbt outputs rebuilt from staging + ref, and ops
# records which reports have already been processed.
#
# -DashboardOnly keeps just dwh + marts (~20 MB) for a machine that only serves
# the React dashboard and never scrapes or runs dbt.
#
# Requires pg_dump on PATH (ships with the PostgreSQL install, e.g.
# C:\Program Files\PostgreSQL\17\bin).
param(
    [string] $DbHost         = "localhost",
    [int]    $Port           = 5433,
    [string] $User           = "postgres",
    [string] $Database       = "fs_market_intelligence",
    [string] $OutFile,
    [switch] $DashboardOnly
)

$ErrorActionPreference = "Stop"

if (-not $OutFile) {
    $OutFile = Join-Path $PSScriptRoot "dumps\$Database.dump"
}

$outDir = Split-Path $OutFile -Parent
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Force $outDir | Out-Null }

if (-not (Get-Command pg_dump -ErrorAction SilentlyContinue)) {
    throw "pg_dump not found on PATH. Add your PostgreSQL bin directory, e.g. C:\Program Files\PostgreSQL\16\bin"
}

# --schema flags restrict the dump; with none, pg_dump takes every schema.
$schemaArgs = @()
if ($DashboardOnly) {
    $schemaArgs = @("--schema=dwh", "--schema=marts")
    Write-Host "Dashboard-only dump: dwh + marts (the ingestion layer will NOT work against this)"
} else {
    Write-Host "Full dump: all schemas (bronze, staging, ref, ops, ai, clean, dwh, marts, public)"
}

Write-Host "Dumping $Database from ${DbHost}:$Port -> $OutFile"

# -Fc = custom format: compressed, restorable with pg_restore, order-independent.
pg_dump --host $DbHost --port $Port --username $User --format=custom `
        --no-owner --no-privileges @schemaArgs --file $OutFile $Database

if ($LASTEXITCODE -ne 0) { throw "pg_dump failed with exit code $LASTEXITCODE" }

$sizeMb = "{0:N1}" -f ((Get-Item $OutFile).Length / 1MB)
Write-Host "Done - $OutFile ($sizeMb MB)"
Write-Host "Next: docker compose up -d --build   (restores on the first run only)"
