#!/usr/bin/env bash
#
# export-nrrd-disbursement.sh
# Export the disbursement fact table and its four dimension tables from the legacy
# NRRD Postgres (nrrd-psql) to CSV, in the exact column order the Directus loader
# (load-disbursement.sql) expects.
#
# These CSVs are drop-in replacements for cms/revenue-data/{disbursement,period,
# fund,location,commodity}.csv — same headers/column order as the checked-in seed.
#
# ---------------------------------------------------------------------------
# Source column names below were reconciled against the live NRRD \d output
# (confirmed 2026-12-10). Each dimension PK is <table>_id (aliased to legacy_id);
# the disbursement amount column is `disbursement` (aliased to amount). Columns that
# are renamed on the way out: period.month->calendar_month, period.period->type,
# fund.fund_class/fund_type->class/type, location.location_name->name,
# location.location_order->sort, commodity.commodity->name,
# commodity.commodity_order->sort. Output CSV headers match the checked-in seed.
# ---------------------------------------------------------------------------
#
# Connection: set these from a `cf connect-to-service --no-client <app> nrrd-psql`
# tunnel (see README.md). SSL is required on cloud.gov RDS.
#
#   PGHOST=localhost PGPORT=<tunnel-port> PGDATABASE=<db> \
#   PGUSER=<user> PGPASSWORD=<pw> PGSSLMODE=require \
#   ./export-nrrd-disbursement.sh [OUTDIR]
#
set -euo pipefail

OUTDIR="${1:-./nrrd-export}"
mkdir -p "$OUTDIR"

: "${PGHOST:?set PGHOST}" "${PGPORT:?set PGPORT}" "${PGDATABASE:?set PGDATABASE}" "${PGUSER:?set PGUSER}"
export PGSSLMODE="${PGSSLMODE:-require}"

run() { psql -v ON_ERROR_STOP=1 -X -q -c "$1"; }

echo "Exporting NRRD disbursement data set -> $OUTDIR"

# --- dimensions ------------------------------------------------------------
# period: Monthly + Fiscal Year (+ Calendar Year) rows; period_id = NRRD period PK.
# NRRD `month` is the calendar month; NRRD `period` holds the period type.
run "\COPY (SELECT period_date, calendar_year, fiscal_month, fiscal_year, month AS calendar_month,
                   period_id AS legacy_id, month_long, month_short, period AS type
            FROM period ORDER BY period_id)
     TO '$OUTDIR/period.csv' WITH (FORMAT csv, HEADER true)"

run "\COPY (SELECT fund_id AS legacy_id, disbursement_type, fund_class AS class, fund_type AS type,
                   recipient, revenue_type, source
            FROM fund ORDER BY fund_id)
     TO '$OUTDIR/fund.csv' WITH (FORMAT csv, HEADER true)"

# location: creation_date/last_update_date are kept to match the seed header; the
# loader ignores them (Directus uses its own date_created/date_updated).
run "\COPY (SELECT location_id AS legacy_id, location_name AS name, fips_code, state, state_name, county,
                   land_class, land_category, land_type, region_type, district_type,
                   offshore_region, location_order AS sort, creation_date, last_update_date
            FROM location ORDER BY location_id)
     TO '$OUTDIR/location.csv' WITH (FORMAT csv, HEADER true)"

run "\COPY (SELECT commodity_id AS legacy_id, creation_date, last_update_date, commodity AS name,
                   commodity_order AS sort, mineral_lease_type, product
            FROM commodity ORDER BY commodity_id)
     TO '$OUTDIR/commodity.csv' WITH (FORMAT csv, HEADER true)"

# --- fact ------------------------------------------------------------------
# NRRD disbursement amount column is `disbursement` (confirmed). raw_disbursement is
# intentionally not exported (it's NRRD's unparsed source string, unused by Directus).
run "\COPY (SELECT commodity_id AS legacy_commodity_id, duplicate_no,
                   fund_id AS legacy_fund_id, location_id AS legacy_location_id,
                   period_id AS legacy_period_id, disbursement AS amount, unit, unit_abbr
            FROM disbursement
            ORDER BY period_id, location_id, fund_id, commodity_id)
     TO '$OUTDIR/disbursement.csv' WITH (FORMAT csv, HEADER true)"

echo "Done. Row counts:"
for f in period fund location commodity disbursement; do
  printf '  %-13s %s\n' "$f" "$(($(wc -l < "$OUTDIR/$f.csv") - 1))"
done
echo "Sanity-check headers against the loader before importing."
