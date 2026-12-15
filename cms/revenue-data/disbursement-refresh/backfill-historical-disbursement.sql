-- backfill-historical-disbursement.sql
-- ADDITIVE restore of entirely-missing disbursement history on upgrade-onrr-cms from a
-- fresh NRRD export (the five CSVs produced by export-nrrd-disbursement.sh).
--
-- WHY THIS EXISTS (vs load-disbursement.sql):
-- load-disbursement.sql does a full TRUNCATE + reload — it replaces the whole fact table
-- with the NRRD export. That is unsafe once the live monthly revenue_data_update pipeline
-- has added rows the export doesn't have (e.g. the newest months), because the reload
-- would drop them. This script instead INSERTS ONLY for periods that currently have NO
-- disbursement rows on the target. That restores entirely-missing periods — notably the
-- FY-only history FY2004–FY2014, which NRRD carries but upgrade lost — while leaving every
-- already-populated period (all of 2015–2026, including pipeline-added rows) untouched and
-- never duplicating a row. NRRD's FY breakdown differs from the pipeline's recomputed one,
-- so scoping to EMPTY periods is what avoids double-counted FY totals.
--
-- PREREQUISITE — DEPLOY THE HOOK FIX FIRST:
-- The monthly revenue_data_update's FY-summarize step used to delete-and-refresh every
-- "complete" fiscal year (12 monthly period rows) and recompute from the monthly rows —
-- which wiped FY2004–2014 (they have the 12 monthly periods but zero monthly disbursements)
-- the last time this history was loaded. The fix (chore/4537, loadFiscalYearDisbursement)
-- skips a fiscal year that has no monthly disbursements to recompute from. Run this backfill
-- only AFTER that fix is live on upgrade, or the next monthly update will erase FY2004–2014
-- again.
--
-- Everything else — matching dimensions by NATURAL KEY (not legacy_id), the COALESCE('')
-- comparisons, the DISTINCT ON uuid maps, the unresolved-FK guard — is identical to
-- load-disbursement.sql. See that file's header for the natural-key rationale.
--
-- Natural keys (text compared with COALESCE(x,'') so '' and NULL match across envs):
--   period    : type, calendar_year, fiscal_year, calendar_month, month_long,
--               fiscal_month, period_date          (= Directus period_unique)
--   fund      : recipient, class, type, revenue_type, source, disbursement_type
--   location  : fips_code, state, county, land_class, land_category, offshore_region
--   commodity : mineral_lease_type, name, product
--
-- RUN IT WRAPPED IN A TRANSACTION YOU CONTROL. Review the printed counts, then COMMIT
-- (or ROLLBACK). Nothing here commits on its own.
--
--   cd <dir with the 5 CSVs>          -- \copy resolves paths from psql's CWD
--   psql "<upgrade Directus conn>" -v ON_ERROR_STOP=1 -f /abs/path/backfill-historical-disbursement.sql

\timing on
\set ON_ERROR_STOP on

BEGIN;

CREATE EXTENSION IF NOT EXISTS pgcrypto;  -- gen_random_uuid()

-- 1) staging (all text; cast on insert) --------------------------------------
CREATE TEMP TABLE stg_period (
  period_date text, calendar_year text, fiscal_month text, fiscal_year text,
  calendar_month text, legacy_id text, month_long text, month_short text, type text
) ON COMMIT DROP;
CREATE TEMP TABLE stg_fund (
  legacy_id text, disbursement_type text, class text, type text,
  recipient text, revenue_type text, source text
) ON COMMIT DROP;
CREATE TEMP TABLE stg_location (
  legacy_id text, name text, fips_code text, state text, state_name text,
  county text, land_class text, land_category text, land_type text,
  region_type text, district_type text, offshore_region text, sort text,
  creation_date text, last_update_date text
) ON COMMIT DROP;
CREATE TEMP TABLE stg_commodity (
  legacy_id text, creation_date text, last_update_date text, name text,
  sort text, mineral_lease_type text, product text
) ON COMMIT DROP;
CREATE TEMP TABLE stg_disbursement (
  legacy_commodity_id text, duplicate_no text, legacy_fund_id text,
  legacy_location_id text, legacy_period_id text, amount text, unit text, unit_abbr text
) ON COMMIT DROP;

\copy stg_period      FROM 'period.csv'       WITH (FORMAT csv, HEADER true)
\copy stg_fund        FROM 'fund.csv'         WITH (FORMAT csv, HEADER true)
\copy stg_location    FROM 'location.csv'     WITH (FORMAT csv, HEADER true)
\copy stg_commodity   FROM 'commodity.csv'    WITH (FORMAT csv, HEADER true)
\copy stg_disbursement FROM 'disbursement.csv' WITH (FORMAT csv, HEADER true)

-- 2) guard: NRRD legacy_id must be unique per dimension in staging (it is the key the
--    fact table references). Abort loudly if not.
DO $$
DECLARE n int;
BEGIN
  SELECT count(*) INTO n FROM (SELECT legacy_id FROM stg_period    GROUP BY legacy_id HAVING count(*)>1) x;
    IF n>0 THEN RAISE EXCEPTION 'stg_period has % duplicate legacy_id', n; END IF;
  SELECT count(*) INTO n FROM (SELECT legacy_id FROM stg_fund      GROUP BY legacy_id HAVING count(*)>1) x;
    IF n>0 THEN RAISE EXCEPTION 'stg_fund has % duplicate legacy_id', n; END IF;
  SELECT count(*) INTO n FROM (SELECT legacy_id FROM stg_location  GROUP BY legacy_id HAVING count(*)>1) x;
    IF n>0 THEN RAISE EXCEPTION 'stg_location has % duplicate legacy_id', n; END IF;
  SELECT count(*) INTO n FROM (SELECT legacy_id FROM stg_commodity GROUP BY legacy_id HAVING count(*)>1) x;
    IF n>0 THEN RAISE EXCEPTION 'stg_commodity has % duplicate legacy_id', n; END IF;
END $$;

-- 3) insert ONLY genuinely-new dimension rows, matched by NATURAL KEY. Existing rows
--    (including their legacy_id) are left untouched. New rows get a fresh uuid and the
--    NRRD legacy_id. Text natural-key columns are stored as-is (NRRD uses '' not NULL).
INSERT INTO period (id, period_date, calendar_year, calendar_month, fiscal_year, fiscal_month,
                    month_long, month_short, type, legacy_id)
SELECT gen_random_uuid(), s.period_date::date, s.calendar_year::int, s.calendar_month::int,
       s.fiscal_year::int, s.fiscal_month::int, s.month_long, s.month_short, s.type, s.legacy_id::int
FROM stg_period s
WHERE NOT EXISTS (
  SELECT 1 FROM period p
  WHERE COALESCE(p.type,'')        = COALESCE(s.type,'')
    AND p.calendar_year            = s.calendar_year::int
    AND p.fiscal_year              = s.fiscal_year::int
    AND p.calendar_month           = s.calendar_month::int
    AND COALESCE(p.month_long,'')  = COALESCE(s.month_long,'')
    AND p.fiscal_month             = s.fiscal_month::int
    AND p.period_date              = s.period_date::date);

INSERT INTO fund (id, disbursement_type, class, type, recipient, revenue_type, source, legacy_id)
SELECT gen_random_uuid(), s.disbursement_type, s.class, s.type, s.recipient, s.revenue_type, s.source, s.legacy_id::int
FROM stg_fund s
WHERE NOT EXISTS (
  SELECT 1 FROM fund f
  WHERE COALESCE(f.recipient,'')         = COALESCE(s.recipient,'')
    AND COALESCE(f.class,'')             = COALESCE(s.class,'')
    AND COALESCE(f.type,'')              = COALESCE(s.type,'')
    AND COALESCE(f.revenue_type,'')      = COALESCE(s.revenue_type,'')
    AND COALESCE(f.source,'')            = COALESCE(s.source,'')
    AND COALESCE(f.disbursement_type,'') = COALESCE(s.disbursement_type,''));

INSERT INTO location (id, name, fips_code, state, state_name, county, land_class, land_category,
                      land_type, region_type, district_type, offshore_region, sort, legacy_id)
SELECT gen_random_uuid(), s.name, s.fips_code, s.state, s.state_name, s.county, s.land_class,
       s.land_category, s.land_type, s.region_type, s.district_type, s.offshore_region,
       s.sort, s.legacy_id::int
FROM stg_location s
WHERE NOT EXISTS (
  SELECT 1 FROM location l
  WHERE COALESCE(l.fips_code,'')       = COALESCE(s.fips_code,'')
    AND COALESCE(l.state,'')           = COALESCE(s.state,'')
    AND COALESCE(l.county,'')          = COALESCE(s.county,'')
    AND COALESCE(l.land_class,'')      = COALESCE(s.land_class,'')
    AND COALESCE(l.land_category,'')   = COALESCE(s.land_category,'')
    AND COALESCE(l.offshore_region,'') = COALESCE(s.offshore_region,''));

INSERT INTO commodity (id, name, sort, mineral_lease_type, product, legacy_id)
SELECT gen_random_uuid(), s.name, s.sort, s.mineral_lease_type, s.product, s.legacy_id::int
FROM stg_commodity s
WHERE NOT EXISTS (
  SELECT 1 FROM commodity c
  WHERE COALESCE(c.mineral_lease_type,'') = COALESCE(s.mineral_lease_type,'')
    AND COALESCE(c.name,'')               = COALESCE(s.name,'')
    AND COALESCE(c.product,'')            = COALESCE(s.product,''));
-- psql prints "INSERT 0 N" for each (N = new rows added for that dimension).

-- 4) build legacy_id -> Directus uuid maps by natural key (covers existing + new rows).
-- Directus can hold more than one row per natural key (the upload hook writes NULLs
-- where NRRD writes '', so COALESCE matching sees twins). DISTINCT ON picks ONE uuid
-- per NRRD id deterministically (smallest uuid); the unpicked twin is simply not used
-- by the new disbursement rows. 4b reports how often this happened.
CREATE TEMP TABLE map_period ON COMMIT DROP AS
SELECT DISTINCT ON (s.legacy_id::int) s.legacy_id::int AS legacy_id, p.id AS uuid
FROM stg_period s JOIN period p
  ON COALESCE(p.type,'')       = COALESCE(s.type,'')
 AND p.calendar_year           = s.calendar_year::int
 AND p.fiscal_year             = s.fiscal_year::int
 AND p.calendar_month          = s.calendar_month::int
 AND COALESCE(p.month_long,'') = COALESCE(s.month_long,'')
 AND p.fiscal_month            = s.fiscal_month::int
 AND p.period_date             = s.period_date::date
ORDER BY s.legacy_id::int, p.id;

CREATE TEMP TABLE map_fund ON COMMIT DROP AS
SELECT DISTINCT ON (s.legacy_id::int) s.legacy_id::int AS legacy_id, f.id AS uuid
FROM stg_fund s JOIN fund f
  ON COALESCE(f.recipient,'')         = COALESCE(s.recipient,'')
 AND COALESCE(f.class,'')             = COALESCE(s.class,'')
 AND COALESCE(f.type,'')              = COALESCE(s.type,'')
 AND COALESCE(f.revenue_type,'')      = COALESCE(s.revenue_type,'')
 AND COALESCE(f.source,'')            = COALESCE(s.source,'')
 AND COALESCE(f.disbursement_type,'') = COALESCE(s.disbursement_type,'')
ORDER BY s.legacy_id::int, f.id;

CREATE TEMP TABLE map_location ON COMMIT DROP AS
SELECT DISTINCT ON (s.legacy_id::int) s.legacy_id::int AS legacy_id, l.id AS uuid
FROM stg_location s JOIN location l
  ON COALESCE(l.fips_code,'')       = COALESCE(s.fips_code,'')
 AND COALESCE(l.state,'')           = COALESCE(s.state,'')
 AND COALESCE(l.county,'')          = COALESCE(s.county,'')
 AND COALESCE(l.land_class,'')      = COALESCE(s.land_class,'')
 AND COALESCE(l.land_category,'')   = COALESCE(s.land_category,'')
 AND COALESCE(l.offshore_region,'') = COALESCE(s.offshore_region,'')
ORDER BY s.legacy_id::int, l.id;

CREATE TEMP TABLE map_commodity ON COMMIT DROP AS
SELECT DISTINCT ON (s.legacy_id::int) s.legacy_id::int AS legacy_id, c.id AS uuid
FROM stg_commodity s JOIN commodity c
  ON COALESCE(c.mineral_lease_type,'') = COALESCE(s.mineral_lease_type,'')
 AND COALESCE(c.name,'')               = COALESCE(s.name,'')
 AND COALESCE(c.product,'')            = COALESCE(s.product,'')
ORDER BY s.legacy_id::int, c.id;

-- 4b) informational: NRRD ids that matched more than one Directus row (duplicate/NULL-
--     twin natural keys). The map used the smallest uuid for each; this is a data-
--     quality signal, not an error.
\echo 'NRRD ids matching >1 Directus row (informational; smallest uuid was used):'
SELECT 'period' AS dim, count(*) FROM (
  SELECT 1 FROM stg_period s JOIN period p
    ON COALESCE(p.type,'')=COALESCE(s.type,'') AND p.calendar_year=s.calendar_year::int
   AND p.fiscal_year=s.fiscal_year::int AND p.calendar_month=s.calendar_month::int
   AND COALESCE(p.month_long,'')=COALESCE(s.month_long,'') AND p.fiscal_month=s.fiscal_month::int
   AND p.period_date=s.period_date::date
  GROUP BY s.legacy_id HAVING count(*)>1) x
UNION ALL SELECT 'fund', count(*) FROM (
  SELECT 1 FROM stg_fund s JOIN fund f
    ON COALESCE(f.recipient,'')=COALESCE(s.recipient,'') AND COALESCE(f.class,'')=COALESCE(s.class,'')
   AND COALESCE(f.type,'')=COALESCE(s.type,'') AND COALESCE(f.revenue_type,'')=COALESCE(s.revenue_type,'')
   AND COALESCE(f.source,'')=COALESCE(s.source,'') AND COALESCE(f.disbursement_type,'')=COALESCE(s.disbursement_type,'')
  GROUP BY s.legacy_id HAVING count(*)>1) x
UNION ALL SELECT 'location', count(*) FROM (
  SELECT 1 FROM stg_location s JOIN location l
    ON COALESCE(l.fips_code,'')=COALESCE(s.fips_code,'') AND COALESCE(l.state,'')=COALESCE(s.state,'')
   AND COALESCE(l.county,'')=COALESCE(s.county,'') AND COALESCE(l.land_class,'')=COALESCE(s.land_class,'')
   AND COALESCE(l.land_category,'')=COALESCE(s.land_category,'') AND COALESCE(l.offshore_region,'')=COALESCE(s.offshore_region,'')
  GROUP BY s.legacy_id HAVING count(*)>1) x
UNION ALL SELECT 'commodity', count(*) FROM (
  SELECT 1 FROM stg_commodity s JOIN commodity c
    ON COALESCE(c.mineral_lease_type,'')=COALESCE(s.mineral_lease_type,'') AND COALESCE(c.name,'')=COALESCE(s.name,'')
   AND COALESCE(c.product,'')=COALESCE(s.product,'')
  GROUP BY s.legacy_id HAVING count(*)>1) x;

-- 5) abort if any fact row's four legacy FKs don't resolve through the maps. (Every NRRD
--    fact row must resolve its dimensions, even the rows we won't insert — a miss means
--    the export and the target dimensions disagree and the run is not trustworthy.)
\echo 'Unresolved fact FK rows (must all be 0):'
SELECT
  count(*) FILTER (WHERE mc.uuid IS NULL) AS missing_commodity,
  count(*) FILTER (WHERE mf.uuid IS NULL) AS missing_fund,
  count(*) FILTER (WHERE ml.uuid IS NULL) AS missing_location,
  count(*) FILTER (WHERE mp.uuid IS NULL) AS missing_period
FROM stg_disbursement s
LEFT JOIN map_commodity mc ON mc.legacy_id = s.legacy_commodity_id::int
LEFT JOIN map_fund      mf ON mf.legacy_id = s.legacy_fund_id::int
LEFT JOIN map_location  ml ON ml.legacy_id = s.legacy_location_id::int
LEFT JOIN map_period    mp ON mp.legacy_id = s.legacy_period_id::int;

DO $$
DECLARE n int;
BEGIN
  SELECT count(*) INTO n
  FROM stg_disbursement s
  LEFT JOIN map_commodity mc ON mc.legacy_id = s.legacy_commodity_id::int
  LEFT JOIN map_fund      mf ON mf.legacy_id = s.legacy_fund_id::int
  LEFT JOIN map_location  ml ON ml.legacy_id = s.legacy_location_id::int
  LEFT JOIN map_period    mp ON mp.legacy_id = s.legacy_period_id::int
  WHERE mc.uuid IS NULL OR mf.uuid IS NULL OR ml.uuid IS NULL OR mp.uuid IS NULL;
  IF n>0 THEN RAISE EXCEPTION '% disbursement rows have unresolved legacy FKs — aborting', n; END IF;
END $$;

-- 6) BACKFILL — insert NRRD fact rows ONLY for target periods that are currently EMPTY ----
-- "Empty" = the resolved Directus period has zero disbursement rows right now. This picks
-- up entirely-missing history (FY2004–2014) and skips every already-populated period, so
-- nothing existing is touched and no FY period can be double-counted. No TRUNCATE, no
-- UPDATE — purely additive.
\echo 'disbursement rows BEFORE (whole table):'
SELECT count(*) AS before_rows, round(sum(amount)::numeric,2) AS before_total FROM disbursement;

\echo 'Target periods currently EMPTY that this backfill will populate (by type):'
SELECT p.type,
       count(DISTINCT p.id) AS empty_periods,
       count(*)             AS rows_to_insert
FROM stg_disbursement s
JOIN map_period mp ON mp.legacy_id = s.legacy_period_id::int
JOIN period p      ON p.id = mp.uuid
WHERE NOT EXISTS (SELECT 1 FROM disbursement d WHERE d.period = mp.uuid)
GROUP BY p.type ORDER BY p.type;

-- The NOT EXISTS reads the pre-statement snapshot, so all rows for an empty period insert
-- together (the statement's own new rows are not visible to its own subquery).
INSERT INTO disbursement (id, fund, location, period, commodity, amount, unit, unit_abbr,
                          duplicate_no, legacy_fund_id, legacy_location_id, legacy_period_id,
                          legacy_commodity_id, date_created)
SELECT gen_random_uuid(), mf.uuid, ml.uuid, mp.uuid, mc.uuid,
       s.amount::numeric, coalesce(nullif(s.unit,''),'dollars'), coalesce(nullif(s.unit_abbr,''),'$'),
       nullif(s.duplicate_no,'')::int,
       s.legacy_fund_id::int, s.legacy_location_id::int, s.legacy_period_id::int, s.legacy_commodity_id::int,
       now()
FROM stg_disbursement s
JOIN map_commodity mc ON mc.legacy_id = s.legacy_commodity_id::int
JOIN map_fund      mf ON mf.legacy_id = s.legacy_fund_id::int
JOIN map_location  ml ON ml.legacy_id = s.legacy_location_id::int
JOIN map_period    mp ON mp.legacy_id = s.legacy_period_id::int
WHERE NOT EXISTS (SELECT 1 FROM disbursement d WHERE d.period = mp.uuid);
-- psql prints "INSERT 0 N" — N is the number of history rows restored.

\echo 'disbursement rows AFTER:'
SELECT count(*) AS after_rows, round(sum(amount)::numeric,2) AS after_total FROM disbursement;
\echo 'AFTER by period type:'
SELECT p.type, count(*) FROM disbursement d JOIN period p ON p.id = d.period GROUP BY p.type ORDER BY p.type;
\echo 'Fiscal Year rows by year (verify FY2004–2014 are now present and 2015+ unchanged):'
SELECT p.fiscal_year, count(*)
FROM disbursement d JOIN period p ON p.id = d.period
WHERE p.type = 'Fiscal Year'
GROUP BY p.fiscal_year ORDER BY p.fiscal_year;

\echo '--------------------------------------------------------------------'
\echo 'Review the counts above (before + restored = after; 2015+ unchanged).'
\echo 'Then:  COMMIT;   (or  ROLLBACK;  to discard)'
\echo '--------------------------------------------------------------------'
-- COMMIT;   -- <- uncomment to auto-commit, or run COMMIT; yourself after review.
