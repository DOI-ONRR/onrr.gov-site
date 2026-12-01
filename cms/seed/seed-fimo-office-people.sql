-- seed-fimo-office-people.sql
-- Restore the office-style people (phone + fax, name = office name, no email) for the 4
-- Federal Indian Minerals Office rows under indian-services. These contacts exist on upgrade
-- but their people O2M was empty (the original people migration dropped slots with no email),
-- leaving bare headers. Sourced from local (where the conversion backfilled them correctly);
-- 8 people across 4 offices. contacts_id resolves by header+section (UUIDs differ per instance),
-- so the script is portable. Person ids reuse local's so local/upgrade stay in sync. Idempotent
-- via ON CONFLICT (id) DO NOTHING. Data-only. Run: psql "$DB_URL" -f cms/seed/seed-fimo-office-people.sql

BEGIN;

-- Preflight: each office contact must resolve to exactly one row on this instance.
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(format('%s / %s -> %s', v.header, v.section, cnt), E'\n') INTO bad FROM (
    SELECT v.header, v.section, (SELECT count(*) FROM contacts c WHERE c.header=v.header AND c.section=v.section) AS cnt
    FROM (VALUES
      ('Crownpoint Census Office', 'Crownpoint, NM'),
      ('Shiprock Agency Probate & Estate Services', 'Shiprock, NM'),
      ('Shiprock Agency Real Estate Services', 'Shiprock, NM'),
      ('Shiprock Census Office', 'Shiprock, NM')
    ) AS v(header, section)
  ) v WHERE v.cnt <> 1;
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'FIMO office contact(s) not uniquely matched:\n%', bad;
  END IF;
END $$;

-- Crownpoint Census Office (Crownpoint, NM)
INSERT INTO contacts_person (id, contacts_id, name, role, role_type, email, phone, fax, is_primary, sort, date_created)
  SELECT '45408225-5984-471c-9c3c-1b0887b16a83'::uuid, c.id, 'Crownpoint Census Office', 'Primary Contact', 'indian', NULL, '505-786-2034', '505-786-2037', true, 1, now()
  FROM contacts c WHERE c.header = 'Crownpoint Census Office' AND c.section = 'Crownpoint, NM'
  ON CONFLICT (id) DO NOTHING;
INSERT INTO contacts_person (id, contacts_id, name, role, role_type, email, phone, fax, is_primary, sort, date_created)
  SELECT 'd681b91b-22e6-4118-8e53-0294cdbb2ebc'::uuid, c.id, 'Crownpoint Census Office', 'Primary Contact', 'indian', NULL, '505-786-2371', NULL, false, 2, now()
  FROM contacts c WHERE c.header = 'Crownpoint Census Office' AND c.section = 'Crownpoint, NM'
  ON CONFLICT (id) DO NOTHING;

-- Shiprock Agency Probate & Estate Services (Shiprock, NM)
INSERT INTO contacts_person (id, contacts_id, name, role, role_type, email, phone, fax, is_primary, sort, date_created)
  SELECT '5e3f5bc4-e804-4d87-8371-4d5ef8a7ea74'::uuid, c.id, 'Shiprock Agency Probate & Estate Services', 'Primary Contact', 'indian', NULL, '505-368-3371', '505-368-3312', true, 1, now()
  FROM contacts c WHERE c.header = 'Shiprock Agency Probate & Estate Services' AND c.section = 'Shiprock, NM'
  ON CONFLICT (id) DO NOTHING;

-- Shiprock Agency Real Estate Services (Shiprock, NM)
INSERT INTO contacts_person (id, contacts_id, name, role, role_type, email, phone, fax, is_primary, sort, date_created)
  SELECT 'af7c0239-60e9-4bc7-8a9a-d702f7f370bd'::uuid, c.id, 'Shiprock Agency Real Estate Services', 'Primary Contact', 'indian', NULL, '505-368-3375', NULL, false, 1, now()
  FROM contacts c WHERE c.header = 'Shiprock Agency Real Estate Services' AND c.section = 'Shiprock, NM'
  ON CONFLICT (id) DO NOTHING;
INSERT INTO contacts_person (id, contacts_id, name, role, role_type, email, phone, fax, is_primary, sort, date_created)
  SELECT 'cebec1bb-158b-491a-a46e-c50a4be8f542'::uuid, c.id, 'Shiprock Agency Real Estate Services', 'Primary Contact', 'indian', NULL, '505-368-3371', '505-368-3312', true, 2, now()
  FROM contacts c WHERE c.header = 'Shiprock Agency Real Estate Services' AND c.section = 'Shiprock, NM'
  ON CONFLICT (id) DO NOTHING;

-- Shiprock Census Office (Shiprock, NM)
INSERT INTO contacts_person (id, contacts_id, name, role, role_type, email, phone, fax, is_primary, sort, date_created)
  SELECT '94b1f35c-eee7-4ca2-8dac-5c4b13ccaf61'::uuid, c.id, 'Shiprock Census Office', 'Primary Contact', 'indian', NULL, '505-368-1334', NULL, false, 1, now()
  FROM contacts c WHERE c.header = 'Shiprock Census Office' AND c.section = 'Shiprock, NM'
  ON CONFLICT (id) DO NOTHING;
INSERT INTO contacts_person (id, contacts_id, name, role, role_type, email, phone, fax, is_primary, sort, date_created)
  SELECT 'cabffedd-d040-48b9-bf47-f259e688e055'::uuid, c.id, 'Shiprock Census Office', 'Primary Contact', 'indian', NULL, '505-368-1373', NULL, false, 2, now()
  FROM contacts c WHERE c.header = 'Shiprock Census Office' AND c.section = 'Shiprock, NM'
  ON CONFLICT (id) DO NOTHING;
INSERT INTO contacts_person (id, contacts_id, name, role, role_type, email, phone, fax, is_primary, sort, date_created)
  SELECT 'f3274a3f-9182-403a-836d-0dc8070f8aca'::uuid, c.id, 'Shiprock Census Office', 'Primary Contact', 'indian', NULL, '505-368-1371', '505-368-1134', true, 3, now()
  FROM contacts c WHERE c.header = 'Shiprock Census Office' AND c.section = 'Shiprock, NM'
  ON CONFLICT (id) DO NOTHING;

-- Verification (expect 8 people across the 4 offices)
SELECT c.header, count(p.id) AS people FROM contacts c
  LEFT JOIN contacts_person p ON p.contacts_id = c.id
  WHERE c.header IN ('Crownpoint Census Office','Shiprock Agency Probate & Estate Services','Shiprock Agency Real Estate Services','Shiprock Census Office')
  GROUP BY c.header ORDER BY c.header;

COMMIT;
