# Migrating Directus Flows Between Environments

This guide covers how to copy flow configurations from one environment to another using the `directus_flows` and `directus_operations` tables, which are **not** captured by `directus schema snapshot`.

There are two approaches:

- **Targeted promotion (recommended for a specific set of flow changes)** — use `scripts/promote-flows.mjs` to promote only the flows you added/changed/deleted, leaving every other flow on the target untouched. Best when the environments already share the same flow/operation UUIDs (true for dev/preview/prod here) and you changed a handful of flows. See [Targeted promotion](#targeted-promotion) below.
- **Full mirror** — a `pg_dump` + `TRUNCATE ... CASCADE` + reimport that makes the target's entire flow set identical to the source. Use only when you really want a wholesale replacement; it deletes flows the source doesn't have. See [Full mirror](#full-mirror) below.

> **CRITICAL for both approaches:** Directus loads flows and operations into memory at startup. A database import has **no effect on the running app** until you restart it:
>
> ```bash
> cf restart <env>-onrr-cms --strategy rolling
> ```
>
> Prod runs 2 instances, so `--strategy rolling` matters. Verify the flows in the Data Studio **after** the restart, not before.
>
> **Environment-specific values:** operation `options` can contain hardcoded hosts, webhook URLs, or tokens that differ per environment. `promote-flows.mjs` warns (on stderr) about any operation whose options mention `preview-onrr`, `dev-onrr`, `localhost`, or `http://`. The `onrr-flows` auth header is already env-neutral (`Bearer {{$env.FLOWS_LOCAL_TOKEN}}`, injected by `migrations/20261001A-onrr-flows-auth-header.js`) — but confirm the target has `FLOWS_LOCAL_TOKEN` set and its flows account is in `ONRR_FLOWS_ALLOWED_ROLES`, or the Publish flows will 401.

---

## Targeted promotion

`scripts/promote-flows.mjs` reads the changed flows from a **source** environment (read-only) and prints an idempotent SQL script to stdout. You review it, then apply the same reviewed file to each target with `psql` and restart.

It handles the schema's quirks automatically: `directus_operations.flow` is `ON DELETE CASCADE` (so deleting a flow removes its operations), the `resolve`/`reject` self-foreign-keys are `NO ACTION` (so operations are inserted with those links NULL, then wired in a second pass — no dropping/restoring constraints), and `user_created` is nulled on promoted rows (it is FK-enforced on insert and the source's editing account may not exist on the target; it is audit-only).

### 1. Open a tunnel to the SOURCE database

```bash
cf connect-to-service --no-client preview-onrr-cms preview-onrr-psql
```

Note the local port, user, password, and db name. Keep this terminal open.

### 2. Generate the promotion SQL

```bash
cd cms
node scripts/promote-flows.mjs \
  --source "postgres://<user>:<pass>@localhost:<port>/<db>" \
  --update <flowId>[,<flowId>...] \
  > promote-flows.sql
```

`--delete` defaults to the flows removed from preview on 2026-12-03 (baked into the script); pass `--delete <id>,...` to override, or `--delete ""` for none. Pass `--null-folder` if a flow's folder id doesn't exist on the target. **Read the stderr warnings** — they flag possible environment-specific values and any dangling operation links.

### 3. Review `promote-flows.sql`

Confirm the updated-flow list, the operation counts, and the delete list are what you expect. This same file goes to every target, so dev and prod end up identical.

### 4. Apply to each target, then restart

Open a tunnel to the target (close the source tunnel first, or use a new tab), then:

```bash
psql "postgres://<user>:<pass>@localhost:<port>/<db>" -v ON_ERROR_STOP=1 -f promote-flows.sql
cf restart <env>-onrr-cms --strategy rolling
```

The script wraps its changes in a single transaction, so a failure rolls back cleanly and leaves the target unchanged. The verification `SELECT`s at the end of the file print the promoted flows, their operation counts, and confirm the deleted flows are gone (expect 0 rows). Apply to **dev first**, smoke-test the flows in Data Studio, then apply the same file to **prod**.

---

## Full mirror

## Prerequisites

- [Cloud Foundry CLI (`cf`)](https://docs.cloudfoundry.org/cf-cli/install-go-cli.html) installed and authenticated
- [`psql`](https://www.postgresql.org/download/) installed locally
- [`pg_dump`](https://www.postgresql.org/docs/current/app-pgdump.html) installed locally
- Access to both source and target environment service instances

---

## Step 1: Open a Tunnel to the Source Database

Use the CF service connect plugin to open a local tunnel to the source database. This example targets the `preview` environment:

```bash
cf connect-to-service --no-client preview-onrr-cms preview-onrr-psql
```

This will output a local port, username, password, and database name. Take note of these — you'll use them to construct the connection string in the next step.

The tunnel will remain open as long as the terminal session is active. **Keep this terminal open** and proceed in a new terminal tab.

---

## Step 2: Export Flows from the Source Database

Using the credentials from Step 1, export the flow-related tables:

```bash
pg_dump "postgres://<username>:<password>@localhost:<port>/<dbname>" \
  -t directus_flows \
  -t directus_operations \
  --data-only \
  --column-inserts \
  -f flows_export.sql
```

Replace `<username>`, `<password>`, `<port>`, and `<dbname>` with the values output in Step 1.

> **Note:** You may see warnings about circular foreign-key constraints on `directus_operations`. This is expected — the table is self-referential (`resolve` and `reject` columns point to other rows in the same table). The import steps below handle this explicitly.

---

## Step 3: Review the Export for Environment-Specific Values

Before importing, open `flows_export.sql` and check for any hardcoded values that differ between environments, such as:

- Internal URLs or API endpoints
- Webhook URLs
- Collection names that may differ
- Access tokens or secrets embedded in operation options

Use `sed` or a text editor to swap these out as needed. For example:

```bash
sed -i 's/dev-onrr.app.cloud.gov/staging-onrr.app.cloud.gov/g' flows_export.sql
```

---

## Step 4: Open a Tunnel to the Target Database

In a new terminal, open a tunnel to the target environment. Close the previous tunnel first if your system limits concurrent sessions, or use a separate terminal tab.

```bash
cf connect-to-service --no-client <target-app-name> <target-db-service-name>
```

Note the new connection credentials output for the target database.

---

## Step 5: Clear Existing Flows on the Target (Optional but Recommended)

If you want a clean replacement rather than an append, truncate the existing flow tables on the target. Connect to the target database:

```bash
psql "postgres://<username>:<password>@localhost:<port>/<dbname>"
```

Then run:

```sql
TRUNCATE directus_flows CASCADE;
```

The `CASCADE` will automatically clear `directus_operations` since it has a foreign key dependency on `directus_flows`.

Exit `psql` with `\q`.

---

## Step 6: Import Flows into the Target Database

`directus_operations` is self-referential — each operation's `resolve` and `reject` columns point to other rows in the same table. This creates a circular foreign key constraint that prevents a clean ordered insert. To work around it without superuser access, temporarily drop the circular constraints before importing and restore them afterward.

**6a. Drop the circular constraints:**

```bash
psql "postgres://<username>:<password>@localhost:<port>/<dbname>"
```

```sql
ALTER TABLE directus_operations DROP CONSTRAINT IF EXISTS directus_operations_resolve_foreign;
ALTER TABLE directus_operations DROP CONSTRAINT IF EXISTS directus_operations_reject_foreign;
```

If you're unsure of the exact constraint names on your target, verify them first:

```sql
SELECT conname FROM pg_constraint
WHERE conrelid = 'directus_operations'::regclass
  AND confrelid = 'directus_operations'::regclass;
```

Exit `psql` with `\q`.

**6b. Run the import:**

```bash
psql "postgres://<username>:<password>@localhost:<port>/<dbname>" \
  < flows_export.sql
```

**6c. Restore the constraints:**

```bash
psql "postgres://<username>:<password>@localhost:<port>/<dbname>"
```

```sql
ALTER TABLE directus_operations
  ADD CONSTRAINT directus_operations_resolve_foreign
  FOREIGN KEY (resolve) REFERENCES directus_operations(id);

ALTER TABLE directus_operations
  ADD CONSTRAINT directus_operations_reject_foreign
  FOREIGN KEY (reject) REFERENCES directus_operations(id);
```

Exit `psql` with `\q`.

---

## Step 7: Verify the Import

Connect to the target database and confirm the flows and operations are present:

```bash
psql "postgres://<username>:<password>@localhost:<port>/<dbname>"
```

```sql
SELECT id, name, status, trigger FROM directus_flows;
SELECT id, name, type, flow FROM directus_operations;
```

---

## Step 8: Set Flow Status on Target

If flows were `active` in the source environment and you want to hold off on activating them in the target, update their status:

```sql
UPDATE directus_flows SET status = 'inactive';
```

Re-enable individual flows by ID once you've confirmed they're configured correctly for the target environment:

```sql
UPDATE directus_flows SET status = 'active' WHERE id = '<flow-uuid>';
```

---

## Notes

- UUIDs are preserved during the database dump, so all operation chains (resolve/reject links between nodes) remain intact.
- This process does **not** migrate webhook secrets or environment variables stored outside the database — those must be managed separately via CF environment variables or the Directus admin UI.
- `directus schema snapshot` covers schema structure only and does **not** include flow or operation data. Run a schema snapshot separately if you also need to promote schema changes.
