-- load-disbursement.sql
-- Refresh the disbursement fact table in upgrade-onrr-cms (Directus Postgres) from a
-- fresh NRRD export (the five CSVs produced by export-nrrd-disbursement.sh).
--
-- Model: the Directus dimension tables (period/fund/location/commodity) each carry a
-- `legacy_id` = the NRRD primary key, and the disbursement fact also stores the NRRD
-- legacy_*_id values. So we:
--   1. stage all five CSVs (everything as text -> no COPY cast surprises),
--   2. INSERT dimension rows whose legacy_id is NOT already present (never modify
--      existing shared rows — revenue/production use the same dimensions),
--   3. verify every fact row's four legacy FKs resolve (abort if not),
--   4. REPLACE the disbursement fact table (TRUNCATE + reload), mapping legacy ids to
--      Directus uuids via legacy_id joins.
--
-- The NRRD disbursement table already contains Monthly AND Fiscal Year rows, so no
-- FY-summarize step is needed; this copies whatever grains the export holds.
--
-- RUN IT WRAPPED IN A TRANSACTION YOU CONTROL. Review the printed counts, then COMMIT
-- (or ROLLBACK). Nothing here commits on its own.
--
--   cd <dir with the 5 CSVs>
--   psql "<upgrade Directus conn string>" -v ON_ERROR_STOP=1 -f load-disbursement.sql
--
-- (-v ON_ERROR_STOP=1 ensures the abort-on-unresolved-FK check actually stops the run.)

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

-- 2) guard: legacy_id must be unique in staging and in the live dimensions, or the
--    fact join below would multiply rows. Abort loudly if violated.
DO $$
DECLARE n int;
BEGIN
  SELECT count(*) INTO n FROM (SELECT legacy_id FROM stg_period GROUP BY legacy_id HAVING count(*)>1) x;
    IF n>0 THEN RAISE EXCEPTION 'stg_period has % duplicate legacy_id', n; END IF;
  SELECT count(*) INTO n FROM (SELECT legacy_id FROM stg_fund GROUP BY legacy_id HAVING count(*)>1) x;
    IF n>0 THEN RAISE EXCEPTION 'stg_fund has % duplicate legacy_id', n; END IF;
  SELECT count(*) INTO n FROM (SELECT legacy_id FROM stg_location GROUP BY legacy_id HAVING count(*)>1) x;
    IF n>0 THEN RAISE EXCEPTION 'stg_location has % duplicate legacy_id', n; END IF;
  SELECT count(*) INTO n FROM (SELECT legacy_id FROM stg_commodity GROUP BY legacy_id HAVING count(*)>1) x;
    IF n>0 THEN RAISE EXCEPTION 'stg_commodity has % duplicate legacy_id', n; END IF;
  SELECT count(*) INTO n FROM (SELECT legacy_id FROM period    WHERE legacy_id IS NOT NULL GROUP BY legacy_id HAVING count(*)>1) x;
    IF n>0 THEN RAISE EXCEPTION 'period has % duplicate legacy_id in target', n; END IF;
  SELECT count(*) INTO n FROM (SELECT legacy_id FROM fund      WHERE legacy_id IS NOT NULL GROUP BY legacy_id HAVING count(*)>1) x;
    IF n>0 THEN RAISE EXCEPTION 'fund has % duplicate legacy_id in target', n; END IF;
  SELECT count(*) INTO n FROM (SELECT legacy_id FROM location  WHERE legacy_id IS NOT NULL GROUP BY legacy_id HAVING count(*)>1) x;
    IF n>0 THEN RAISE EXCEPTION 'location has % duplicate legacy_id in target', n; END IF;
  SELECT count(*) INTO n FROM (SELECT legacy_id FROM commodity WHERE legacy_id IS NOT NULL GROUP BY legacy_id HAVING count(*)>1) x;
    IF n>0 THEN RAISE EXCEPTION 'commodity has % duplicate legacy_id in target', n; END IF;
END $$;

-- 3) insert ONLY new dimension rows (by legacy_id). Existing rows are left untouched.
INSERT INTO period (id, period_date, calendar_year, calendar_month, fiscal_year, fiscal_month,
                    month_long, month_short, type, legacy_id)
SELECT gen_random_uuid(), s.period_date::date, nullif(s.calendar_year,'')::int,
       nullif(s.calendar_month,'')::int, nullif(s.fiscal_year,'')::int, nullif(s.fiscal_month,'')::int,
       nullif(s.month_long,''), nullif(s.month_short,''), s.type, s.legacy_id::int
FROM stg_period s
WHERE NOT EXISTS (SELECT 1 FROM period p WHERE p.legacy_id = s.legacy_id::int);
-- psql prints "INSERT 0 N" for each of the four dimension inserts below.

INSERT INTO fund (id, disbursement_type, class, type, recipient, revenue_type, source, legacy_id)
SELECT gen_random_uuid(), nullif(s.disbursement_type,''), nullif(s.class,''), nullif(s.type,''),
       nullif(s.recipient,''), nullif(s.revenue_type,''), nullif(s.source,''), s.legacy_id::int
FROM stg_fund s
WHERE NOT EXISTS (SELECT 1 FROM fund f WHERE f.legacy_id = s.legacy_id::int);

INSERT INTO location (id, name, fips_code, state, state_name, county, land_class, land_category,
                      land_type, region_type, district_type, offshore_region, sort, legacy_id)
SELECT gen_random_uuid(), nullif(s.name,''), nullif(s.fips_code,''), nullif(s.state,''),
       nullif(s.state_name,''), nullif(s.county,''), nullif(s.land_class,''), nullif(s.land_category,''),
       nullif(s.land_type,''), nullif(s.region_type,''), nullif(s.district_type,''),
       nullif(s.offshore_region,''), nullif(s.sort,'')::int, s.legacy_id::int
FROM stg_location s
WHERE NOT EXISTS (SELECT 1 FROM location l WHERE l.legacy_id = s.legacy_id::int);

INSERT INTO commodity (id, name, sort, mineral_lease_type, product, legacy_id)
SELECT gen_random_uuid(), nullif(s.name,''), nullif(s.sort,'')::int, nullif(s.mineral_lease_type,''),
       nullif(s.product,''), s.legacy_id::int
FROM stg_commodity s
WHERE NOT EXISTS (SELECT 1 FROM commodity c WHERE c.legacy_id = s.legacy_id::int);

-- 4) abort if any fact row's legacy FKs don't resolve (would be silently dropped).
\echo 'Unresolved fact FK rows (must be 0):'
SELECT
  count(*) FILTER (WHERE c.id IS NULL) AS missing_commodity,
  count(*) FILTER (WHERE f.id IS NULL) AS missing_fund,
  count(*) FILTER (WHERE l.id IS NULL) AS missing_location,
  count(*) FILTER (WHERE p.id IS NULL) AS missing_period
FROM stg_disbursement s
LEFT JOIN commodity c ON c.legacy_id = s.legacy_commodity_id::int
LEFT JOIN fund      f ON f.legacy_id = s.legacy_fund_id::int
LEFT JOIN location  l ON l.legacy_id = s.legacy_location_id::int
LEFT JOIN period    p ON p.legacy_id = s.legacy_period_id::int;

DO $$
DECLARE n int;
BEGIN
  SELECT count(*) INTO n
  FROM stg_disbursement s
  LEFT JOIN commodity c ON c.legacy_id = s.legacy_commodity_id::int
  LEFT JOIN fund      f ON f.legacy_id = s.legacy_fund_id::int
  LEFT JOIN location  l ON l.legacy_id = s.legacy_location_id::int
  LEFT JOIN period    p ON p.legacy_id = s.legacy_period_id::int
  WHERE c.id IS NULL OR f.id IS NULL OR l.id IS NULL OR p.id IS NULL;
  IF n>0 THEN RAISE EXCEPTION '% disbursement rows have unresolved legacy FKs — aborting', n; END IF;
END $$;

-- 5) replace the fact table ---------------------------------------------------
\echo 'disbursement rows BEFORE:'
SELECT count(*) AS before_rows, round(sum(amount)::numeric,2) AS before_total FROM disbursement;

-- TRUNCATE is fine for a leaf fact table. If a FK references disbursement (e.g. a
-- disbursement_flat maintained with an FK), switch to TRUNCATE ... CASCADE only after
-- confirming what it cascades to, or use DELETE FROM disbursement; instead.
TRUNCATE disbursement;

INSERT INTO disbursement (id, fund, location, period, commodity, amount, unit, unit_abbr,
                          duplicate_no, legacy_fund_id, legacy_location_id, legacy_period_id,
                          legacy_commodity_id, date_created)
SELECT gen_random_uuid(), f.id, l.id, p.id, c.id,
       s.amount::numeric, coalesce(nullif(s.unit,''),'dollars'), coalesce(nullif(s.unit_abbr,''),'$'),
       nullif(s.duplicate_no,'')::int,
       s.legacy_fund_id::int, s.legacy_location_id::int, s.legacy_period_id::int, s.legacy_commodity_id::int,
       now()
FROM stg_disbursement s
JOIN commodity c ON c.legacy_id = s.legacy_commodity_id::int
JOIN fund      f ON f.legacy_id = s.legacy_fund_id::int
JOIN location  l ON l.legacy_id = s.legacy_location_id::int
JOIN period    p ON p.legacy_id = s.legacy_period_id::int;

\echo 'disbursement rows AFTER (compare to the export counts):'
SELECT count(*) AS after_rows, round(sum(amount)::numeric,2) AS after_total FROM disbursement;
\echo 'AFTER by period type:'
SELECT p.type, count(*) FROM disbursement d JOIN period p ON p.id = d.period GROUP BY p.type ORDER BY p.type;

\echo '--------------------------------------------------------------------'
\echo 'Review the counts above. Then:  COMMIT;   (or  ROLLBACK;  to discard)'
\echo '--------------------------------------------------------------------'
-- COMMIT;   -- <- uncomment to auto-commit, or run COMMIT; yourself after review.
