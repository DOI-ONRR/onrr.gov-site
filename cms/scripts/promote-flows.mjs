#!/usr/bin/env node
/**
 * promote-flows.mjs — generate an idempotent SQL script that promotes a STRUCTURAL
 * set of Directus flow changes from one environment (SOURCE, e.g. preview) to the
 * others (dev, prod), given that all three environments already share the same
 * flow/operation UUIDs.
 *
 * It READS ONLY from SOURCE and prints SQL to stdout. It never mutates anything.
 * Apply the generated SQL yourself with psql against each target, then rolling-restart
 * the CMS (flows are cached in memory): see cms/FLOWS_MIGRATION.md.
 *
 * What the generated SQL does, inside a single transaction:
 *   - UPDATED flows: for each, delete its existing operations, upsert the flow row,
 *     re-insert SOURCE's current operations with resolve/reject NULL, then wire the
 *     resolve/reject links in a second pass (the self-referential FKs are NO ACTION,
 *     so links must point at rows that already exist).
 *   - DELETED flows: delete the flow rows by id; directus_operations.flow is
 *     ON DELETE CASCADE, so their operations are removed automatically.
 *
 * Column choices (see schema introspection in cms/FLOWS_MIGRATION.md):
 *   - user_created is nulled on every promoted row. It is ON DELETE SET NULL and
 *     FK-enforced on insert; the account that edited the flow in SOURCE may not exist
 *     in the target, and it is audit-only metadata with no functional effect.
 *   - folder is preserved (environments share ids). The transaction is atomic, so if a
 *     folder id is ever missing in the target the whole apply rolls back cleanly and
 *     you can re-run with --null-folder.
 *
 * Usage:
 *   cd cms
 *   node scripts/promote-flows.mjs \
 *     --source "postgres://USER:PASS@localhost:PORT/DB" \
 *     --update <flowId>[,<flowId>...] \
 *     [--delete <flowId>[,<flowId>...]] \
 *     [--null-folder] \
 *     > promote-flows.sql
 *
 * --source may also be supplied via the PROMOTE_SOURCE_DB env var.
 * --delete defaults to the 11 flows removed in preview on 2026-12-03 (see DEFAULT_DELETE_IDS).
 */

import pg from 'pg';

// The 11 flows deleted in preview (2026-12-03). Override with --delete if needed.
const DEFAULT_DELETE_IDS = [
  '3b01d511-b2ae-4f04-a14f-38eaec857485',
  'aa9d1bd2-85a8-41ee-ba34-4b66537d7e07',
  '127f0a0e-5fa8-4acc-9fd1-db004a57f38a',
  '49182a53-6edc-4e8d-b189-27cd33c65ae4',
  'db576908-36a1-4730-ac7d-477209995557',
  'ced5d50b-054b-41a1-92f3-913bf9664548',
  'ddf04580-4e04-44a4-a6a8-e48175d0260e',
  'be8dfd73-ee17-4767-83d5-9fc82c2ee3bc',
  '0664e1b2-b978-4bb6-b3a1-124e764e1b56',
  'af676dff-ccfe-4b80-8e79-e3daaae9c445',
  '827e779c-b4c9-4629-97cd-ece575f7a0ce',
];

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function parseArgs(argv) {
  const out = { source: process.env.PROMOTE_SOURCE_DB || '', update: [], delete: null, nullFolder: false };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--source') out.source = argv[++i];
    else if (a === '--update') out.update = splitIds(argv[++i]);
    else if (a === '--delete') out.delete = splitIds(argv[++i]);
    else if (a === '--null-folder') out.nullFolder = true;
    else die(`Unknown argument: ${a}`);
  }
  if (out.delete === null) out.delete = [...DEFAULT_DELETE_IDS];
  return out;
}

const splitIds = s => String(s || '').split(',').map(x => x.trim()).filter(Boolean);
const die = msg => { console.error(`error: ${msg}`); process.exit(1); };
const warn = msg => console.error(`warning: ${msg}`);

/** Escape a JS value into a SQL literal. standard_conforming_strings is on (PG default),
 *  so backslashes are literal; we only need to double single quotes. */
function lit(value, kind) {
  if (value === null || value === undefined) return 'NULL';
  if (kind === 'int') return String(Number.parseInt(value, 10));
  if (kind === 'json') {
    const text = typeof value === 'string' ? value : JSON.stringify(value);
    return `'${text.replace(/'/g, "''")}'::json`;
  }
  if (kind === 'ts') {
    const iso = value instanceof Date ? value.toISOString() : String(value);
    return `'${iso.replace(/'/g, "''")}'::timestamptz`;
  }
  // text / uuid / varchar
  return `'${String(value).replace(/'/g, "''")}'`;
}

const FLOW_COLS = ['id', 'name', 'icon', 'color', 'description', 'status', 'trigger',
  'accountability', 'options', 'operation', 'date_created', 'user_created', 'folder'];
const OP_COLS = ['id', 'name', 'key', 'type', 'position_x', 'position_y', 'options',
  'resolve', 'reject', 'flow', 'date_created', 'user_created'];

function flowValues(f, nullFolder) {
  return [
    lit(f.id), lit(f.name), lit(f.icon), lit(f.color), lit(f.description),
    lit(f.status), lit(f.trigger), lit(f.accountability), lit(f.options, 'json'),
    lit(f.operation), lit(f.date_created, 'ts'),
    'NULL', // user_created — see header
    nullFolder ? 'NULL' : lit(f.folder),
  ].join(', ');
}

// Operation row with resolve/reject forced NULL (wired in a second pass).
function opValuesNullLinks(o) {
  return [
    lit(o.id), lit(o.name), lit(o.key), lit(o.type),
    lit(o.position_x, 'int'), lit(o.position_y, 'int'), lit(o.options, 'json'),
    'NULL', 'NULL', // resolve, reject
    lit(o.flow), lit(o.date_created, 'ts'),
    'NULL', // user_created — see header
  ].join(', ');
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  if (!args.source) die('--source (or PROMOTE_SOURCE_DB) is required');
  if (args.update.length === 0) die('--update needs at least one flow id');

  for (const id of [...args.update, ...args.delete]) {
    if (!UUID_RE.test(id)) die(`not a uuid: ${id}`);
  }
  const overlap = args.update.filter(id => args.delete.includes(id));
  if (overlap.length) die(`flow id in both --update and --delete: ${overlap.join(', ')}`);

  const client = new pg.Client({ connectionString: args.source });
  await client.connect();

  // Pull the updated flows and their operations from SOURCE.
  const flows = (await client.query(
    `SELECT ${FLOW_COLS.join(',')} FROM directus_flows WHERE id = ANY($1::uuid[]) ORDER BY name`,
    [args.update],
  )).rows;

  const foundIds = new Set(flows.map(f => f.id));
  const missing = args.update.filter(id => !foundIds.has(id));
  if (missing.length) die(`these --update ids are not in SOURCE: ${missing.join(', ')}`);

  const ops = (await client.query(
    `SELECT ${OP_COLS.join(',')} FROM directus_operations WHERE flow = ANY($1::uuid[]) ORDER BY flow, key`,
    [args.update],
  )).rows;
  await client.end();

  // --- sanity: resolve/reject targets must be within the same promoted flow set ---
  const opIds = new Set(ops.map(o => o.id));
  for (const o of ops) {
    for (const col of ['resolve', 'reject']) {
      if (o[col] && !opIds.has(o[col])) {
        warn(`op ${o.id} (${o.key}) ${col} -> ${o[col]} points outside the updated flows; the link will be skipped. Check that flow is in --update.`);
      }
    }
  }

  // --- warn on possibly environment-specific values in operation options ---
  const SUSPECT = /preview-onrr|dev-onrr|localhost|127\.0\.0\.1|http:\/\//i;
  for (const o of ops) {
    const text = typeof o.options === 'string' ? o.options : JSON.stringify(o.options ?? {});
    if (SUSPECT.test(text)) {
      const hit = text.match(SUSPECT)?.[0];
      warn(`op ${o.id} (${o.key}, type=${o.type}) options contain "${hit}" — review for environment-specific values before applying to prod.`);
    }
  }

  // ---------------------------------------------------------------- emit SQL
  const p = s => process.stdout.write(s + '\n');
  const inList = ids => ids.map(id => `'${id}'`).join(',\n    ');

  p('-- Generated by cms/scripts/promote-flows.mjs — promote structural flow changes.');
  p(`-- Source read at ${new Date().toISOString()}.`);
  p(`-- Updated flows: ${flows.length}; operations: ${ops.length}; deleted flows: ${args.delete.length}.`);
  p('-- Apply with psql against a target, then: cf restart <env>-onrr-cms --strategy rolling');
  p('');
  p('BEGIN;');
  p('');
  p('-- ===== UPDATED FLOWS: replace operation sets + upsert flow rows =====');
  p('');
  p('-- 1) Clear existing operations for the updated flows. All of a flow\'s operations');
  p('--    are removed together, so the NO ACTION resolve/reject self-FKs stay satisfied.');
  p(`DELETE FROM directus_operations WHERE flow IN (\n    ${inList(args.update)}\n);`);
  p('');
  p('-- 2) Upsert the flow rows (user_created nulled; entry operation set here, no FK on it).');
  p(`INSERT INTO directus_flows (${FLOW_COLS.join(', ')}) VALUES`);
  p(flows.map(f => `  (${flowValues(f, args.nullFolder)})`).join(',\n') + '');
  p('ON CONFLICT (id) DO UPDATE SET');
  p(FLOW_COLS.filter(c => c !== 'id').map(c => `  ${c} = EXCLUDED.${c}`).join(',\n') + ';');
  p('');
  p('-- 3) Insert the operations with resolve/reject NULL (links wired in step 4).');
  p(`INSERT INTO directus_operations (${OP_COLS.join(', ')}) VALUES`);
  p(ops.map(o => `  (${opValuesNullLinks(o)})`).join(',\n') + ';');
  p('');
  p('-- 4) Wire resolve/reject now that every target row exists.');
  let wired = 0;
  for (const o of ops) {
    const sets = [];
    if (o.resolve && opIds.has(o.resolve)) sets.push(`resolve = ${lit(o.resolve)}`);
    if (o.reject && opIds.has(o.reject)) sets.push(`reject = ${lit(o.reject)}`);
    if (sets.length) { p(`UPDATE directus_operations SET ${sets.join(', ')} WHERE id = ${lit(o.id)};`); wired++; }
  }
  if (!wired) p('-- (no resolve/reject links to wire)');
  p('');
  p('-- ===== DELETED FLOWS: remove by id (operations cascade) =====');
  p(`DELETE FROM directus_flows WHERE id IN (\n    ${inList(args.delete)}\n);`);
  p('');
  p('COMMIT;');
  p('');
  p('-- ===== verification (read-only) =====');
  p(`SELECT id, name, status FROM directus_flows WHERE id IN (\n    ${inList(args.update)}\n) ORDER BY name;`);
  p(`SELECT flow, count(*) AS ops FROM directus_operations WHERE flow IN (\n    ${inList(args.update)}\n) GROUP BY flow;`);
  p(`SELECT count(*) AS should_be_zero FROM directus_flows WHERE id IN (\n    ${inList(args.delete)}\n);`);

  warn(`done: ${flows.length} updated flow(s), ${ops.length} operation(s), ${args.delete.length} deleted flow(s).`);
}

main().catch(e => { console.error(e); process.exit(1); });
