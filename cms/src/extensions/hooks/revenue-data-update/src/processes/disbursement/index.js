/**
 * Disbursement data update process.
 *
 * Processes a disbursement data file uploaded to Directus,
 * transforming and loading the reference data into the appropriate tables.
 */

import { getFileContents, parseCsv, yieldToEventLoop, chunk } from '../shared/index.js';

// Insert batch size for the disbursement fact table, and how often to yield to the event
// loop inside the synchronous transform/aggregate loops (see ../shared/batch.js).
const INSERT_CHUNK_SIZE = 500;
const YIELD_EVERY = 500;
import { DISBURSEMENT_FIELD_MAP } from './fieldMappings.js';
import {
  transformDisbursementRecord,
  transformFipsCode,
  createFipsCodeLookup,
  buildFundRecord,
  buildLocationRecord,
  buildPeriodRecord,
} from '../../transformers/disbursement/index.js';

/**
 * Main entry point for the disbursement update process.
 *
 * @param {string} fileId - The GUID of the uploaded file in Directus
 * @param {Object} context - Directus hook context containing services
 * @param {Object} context.services - Directus services (ItemsService, FilesService, etc.)
 * @param {Object} context.database - Knex database instance
 * @param {Object} context.schema - Database schema
 * @param {Object} context.accountability - User accountability info
 * @param {Object} context.getSchema - Function to get current schema
 * @returns {Promise<Object>} - Result summary of the update process
 */
export async function processDisbursementUpdate(fileId, context) {
  const { services, database, schema, accountability } = context;

  const result = {
    fileId,
    startedAt: new Date().toISOString(),
    completedAt: null,
    success: null,
    recordsProcessed: 0,
    recordsSkipped: 0,
    fundsCreated: 0,
    locationsCreated: 0,
    periodsCreated: 0,
    disbursementsCreated: 0,
    disbursementsSkipped: 0,
    errors: [],
  };

  try {
    // Step 1 - Retrieve the file from Directus
    const fileContents = await getFileContents(fileId, { services, schema, accountability });

    // Step 2 - Parse the file contents (CSV)
    const records = await parseCsv(fileContents, DISBURSEMENT_FIELD_MAP);

    // Step 3 - Transform each record using disbursement transformers
    const { ItemsService } = services;
    const countyLookupService = new ItemsService('county_lookup', {
      schema,
      accountability,
    });
    const lookupFipsCode = createFipsCodeLookup(countyLookupService);

    const transformedRecords = [];
    let transformCount = 0;
    for (const record of records) {
      // Apply synchronous transformations
      let transformed = transformDisbursementRecord(record);

      // Skip records filtered out by transformations (e.g., disbursement = '-')
      if (transformed === null) {
        result.recordsSkipped++;
        continue;
      }

      // Apply async FIPS code lookup (memoized per county/state in createFipsCodeLookup)
      transformed = await transformFipsCode(transformed, lookupFipsCode);

      transformedRecords.push(transformed);
      result.recordsProcessed++;

      // Yield periodically so a warm-cache (synchronous) run doesn't stall the event loop.
      if (++transformCount % YIELD_EVERY === 0) await yieldToEventLoop();
    }

    // Steps 4-6: Build deduplicated reference data maps in a single pass
    // Maps store { record, id } - id is populated during insert/query phase
    const fundService = new ItemsService('fund', { schema, accountability });
    const locationService = new ItemsService('location', { schema, accountability });
    const periodService = new ItemsService('period', { schema, accountability });
    const commodityService = new ItemsService('commodity', { schema, accountability });

    const fundMap = new Map();
    const locationMap = new Map();
    const periodMap = new Map();
    const commodityMap = new Map();

    let dedupCount = 0;
    for (const record of transformedRecords) {
      // Build and deduplicate fund record
      const fundRecord = buildFundRecord(record);
      const fundKey = [
        fundRecord.type,
        fundRecord.class,
        fundRecord.recipient,
        fundRecord.revenue_type,
        fundRecord.source,
        fundRecord.disbursement_type,
      ].join('|');
      if (!fundMap.has(fundKey)) {
        fundMap.set(fundKey, { record: fundRecord, id: null });
      }

      // Build and deduplicate location record
      const locationRecord = buildLocationRecord(record);
      const locationKey = [
        locationRecord.land_class,
        locationRecord.land_category,
        locationRecord.state,
        locationRecord.county,
        locationRecord.fips_code,
      ].join('|');
      if (!locationMap.has(locationKey)) {
        locationMap.set(locationKey, { record: locationRecord, id: null });
      }

      // Build and deduplicate period record
      const periodRecord = buildPeriodRecord(record);
      if (periodRecord !== null) {
        const periodKey = periodRecord.period_date;
        if (!periodMap.has(periodKey)) {
          periodMap.set(periodKey, { record: periodRecord, id: null });
        }
      }

      // Track and deduplicate commodity
      if (!commodityMap.has(record.commodity)) {
        commodityMap.set(record.commodity, { commodity: record.commodity, id: null});
      }

      if (++dedupCount % YIELD_EVERY === 0) await yieldToEventLoop();
    }

    // Step 4 - Query/insert fund records and store IDs
    for (const [key, entry] of fundMap.entries()) {
      try {
        // Check if fund already exists
        const existing = await fundService.readByQuery({
          filter: {
            type: { _eq: entry.record.type },
            class: { _eq: entry.record.class },
            recipient: { _eq: entry.record.recipient },
            revenue_type: { _eq: entry.record.revenue_type },
            source: { _eq: entry.record.source },
            disbursement_type: { _eq: entry.record.disbursement_type },
          },
          fields: ['id'],
          limit: 1,
        });

        if (existing.length > 0) {
          entry.id = existing[0].id;
        } else {
          const newId = await fundService.createOne(entry.record);
          entry.id = newId;
          result.fundsCreated++;
        }
      } catch (error) {
        result.errors.push({
          type: 'fund_insert',
          record: entry.record,
          message: error.message,
        });
      }
    }

    // Step 5 - Query/insert location records and store IDs
    for (const [key, entry] of locationMap.entries()) {
      try {
        // Check if location already exists
        const existing = await locationService.readByQuery({
          filter: {
            land_class: { _eq: entry.record.land_class },
            land_category: { _eq: entry.record.land_category },
            county: { _eq: entry.record.county },
            state: { _eq: entry.record.state },
            fips_code: { _eq: entry.record.fips_code },
            offshore_region: { _empty: true },
          },
          fields: ['id'],
          limit: 1,
        });

        if (existing.length > 0) {
          entry.id = existing[0].id;
        } else {
          const newId = await locationService.createOne(entry.record);
          entry.id = newId;
          result.locationsCreated++;
        }
      } catch (error) {
        result.errors.push({
          type: 'location_insert',
          record: entry.record,
          message: error.message,
        });
      }
    }

    // Step 6 - Query/insert period records and store IDs
    for (const [key, entry] of periodMap.entries()) {
      try {
        // Check if period already exists
        const existing = await periodService.readByQuery({
          filter: {
            // Disambiguate by type: Monthly, Calendar Year, and Fiscal Year periods can
            // share a period_date (all three sit on Jan 1), so a date-only lookup could bind
            // a January monthly row to the CY/FY period that happened to match first.
            type: { _eq: entry.record.type },
            period_date: { _eq: entry.record.period_date },
          },
          fields: ['id'],
          limit: 1,
        });

        if (existing.length > 0) {
          entry.id = existing[0].id;
        } else {
          const newId = await periodService.createOne(entry.record);
          entry.id = newId;
          result.periodsCreated++;
        }
      } catch (error) {
        result.errors.push({
          type: 'period_insert',
          record: entry.record,
          message: error.message,
        });
      }
    }

    // Step 7 - Retrieve commodity record
    for (const [key, entry] of commodityMap.entries()) {
      try {
        const commodity = await commodityService.readByQuery({
          filter: {
            name: { _eq: entry.commodity },
            _or: [
                { product: { _eq: entry.commodity } },
                { product: { _empty: true } }
            ],
            mineral_lease_type: { _empty: true }
          },
          fields: ['id'],
          limit: 1,
        });   

        entry.id = commodity[0].id;

      } catch (error) {
        result.errors.push({
          type: 'commodity_read',
          commodity: entry.commodity,
          message: error.message,
        });
      }
    }

    // Step 8 - Insert disbursement records using cached IDs
    const disbursementService = new ItemsService('disbursement', { schema, accountability });

    let disbursementRecords = [];

    let buildCount = 0;
    for (const record of transformedRecords) {
      // Build the related records to get lookup keys
      const fundRecord = buildFundRecord(record);
      const locationRecord = buildLocationRecord(record);
      const periodRecord = buildPeriodRecord(record);

      if (periodRecord === null) {
        result.errors.push({
          type: 'disbursement_skip',
          message: 'Invalid period date',
          record: { month: record.month, calendar_year: record.calendar_year },
        });
        continue;
      }

      // Get fund ID from map
      const fundKey = [
        fundRecord.type,
        fundRecord.class,
        fundRecord.recipient,
        fundRecord.revenue_type,
        fundRecord.source,
        fundRecord.disbursement_type,
      ].join('|');
      const fundId = fundMap.get(fundKey)?.id;

      // Get location ID from map
      const locationKey = [
        locationRecord.land_class,
        locationRecord.land_category,
        locationRecord.state,
        locationRecord.county,
        locationRecord.fips_code,
      ].join('|');
      const locationId = locationMap.get(locationKey)?.id;

      // Get period ID from map
      const periodKey = periodRecord.period_date;
      const periodId = periodMap.get(periodKey)?.id;

      // Get commodity ID from map
      const commodityId = commodityMap.get(record.commodity)?.id;

      // Skip if any foreign key is missing
      if (!fundId || !locationId || !periodId || !commodityId) {
        result.errors.push({
          type: 'disbursement_skip',
          message: 'Missing foreign key',
          details: { fundId, locationId, periodId, commodityId },
        });
        continue;
      }

      // Parse disbursement amount
      const amount = parseFloat(record.disbursement?.replace(/,/g, '') || '0');

      disbursementRecords.push({
        fund: fundId,
        location: locationId,
        period: periodId,
        commodity: commodityId,
        amount,
        unit: record.unit || 'dollars',
        unit_abbr: record.unit_abbr || '$',
      });

      if (++buildCount % YIELD_EVERY === 0) await yieldToEventLoop();
    }

    // Aggregate disbursement data
    const disbursementAggregate = new Map();

    let aggregateCount = 0;
    for (const record of disbursementRecords) {
      const key = `${record.location}:${record.period}:${record.fund}:${record.commodity}`;

      if (disbursementAggregate.has(key)) {
        disbursementAggregate.get(key).amount += record.amount;
        disbursementAggregate.get(key).duplicate_no++;
      } else {
        disbursementAggregate.set(key, {
          location: record.location,
          period: record.period,
          fund: record.fund,
          commodity: record.commodity,
          amount: record.amount,
          unit: record.unit,
          unit_abbr: record.unit_abbr,
          duplicate_no: 1
        });
      }

      if (++aggregateCount % YIELD_EVERY === 0) await yieldToEventLoop();
    }

    // Idempotency + bulk insert. Instead of a read-then-insert per aggregated row (thousands
    // of sequential round-trips that keep the request — and the event loop — busy), fetch every
    // existing fact row for this load's periods in ONE query, skip the rows that already exist,
    // and bulk-insert the rest in chunks (yielding between them). Scoping the existence read by
    // period is correct because the natural key (location+period+fund+commodity) always
    // includes one of these periods — same ON CONFLICT DO NOTHING semantics as before.
    const aggregatedRows = [...disbursementAggregate.values()];
    const loadPeriodIds = [...new Set(aggregatedRows.map((r) => r.period))];

    const naturalKey = (r) => `${r.location}:${r.period}:${r.fund}:${r.commodity}`;
    const existingKeys = new Set();
    let existenceReadFailed = false;

    if (loadPeriodIds.length > 0) {
      try {
        const existingRows = await disbursementService.readByQuery({
          filter: { period: { _in: loadPeriodIds } },
          fields: ['location', 'period', 'fund', 'commodity'],
          limit: -1,
        });
        for (const r of existingRows) existingKeys.add(naturalKey(r));
      } catch (error) {
        // Don't risk duplicating rows we couldn't verify — skip the insert phase on a read
        // failure (same net effect as the old per-row read throwing before its insert).
        existenceReadFailed = true;
        result.errors.push({ type: 'disbursement_insert', message: error.message });
      }
    }

    if (!existenceReadFailed) {
      const toInsert = [];
      for (const row of aggregatedRows) {
        if (existingKeys.has(naturalKey(row))) {
          result.disbursementsSkipped++;
        } else {
          toInsert.push(row);
        }
      }

      for (const batch of chunk(toInsert, INSERT_CHUNK_SIZE)) {
        try {
          await disbursementService.createMany(batch);
          result.disbursementsCreated += batch.length;
        } catch (error) {
          result.errors.push({ type: 'disbursement_insert', message: error.message });
        }
        await yieldToEventLoop();
      }
    }

    // Step 8b - Summarize fiscal-year disbursements from the monthly rows.
    // Mirrors nrrd's summarize_fy_disbursements (and this repo's loadFiscalYearRevenue):
    // roll each complete fiscal year's monthly disbursements onto its 'Fiscal Year' period row.
    await loadFiscalYearDisbursement(periodService, disbursementService, result);

    // Step 9 - Update process status/log
    result.completedAt = new Date().toISOString();
    result.success = result.errors.length === 0;

    console.log('[Disbursement Update] Process completed:', {
      fileId: result.fileId,
      recordsProcessed: result.recordsProcessed,
      recordsSkipped: result.recordsSkipped,
      fundsCreated: result.fundsCreated,
      locationsCreated: result.locationsCreated,
      periodsCreated: result.periodsCreated,
      disbursementsCreated: result.disbursementsCreated,
      disbursementsSkipped: result.disbursementsSkipped,
      errorCount: result.errors.length,
      success: result.success,
    });

  } catch (error) {
    result.errors.push({
      message: error.message,
      stack: error.stack,
    });
    result.success = false;
    result.completedAt = new Date().toISOString();

    console.error('[Disbursement Update] Process failed:', {
      fileId: result.fileId,
      error: error.message,
    });
  }

  return result;
}

/**
 * Summarizes fiscal-year disbursements by aggregating each complete fiscal year's monthly
 * disbursement rows onto that year's pre-existing 'Fiscal Year' period row.
 *
 * Mirrors nrrd's `summarize_fy_disbursements`: delete-and-refresh — each complete fiscal year's
 * existing FY disbursement rows are cleared and recomputed, so corrected monthly data is reflected
 * on a re-run. The 'Fiscal Year' period rows are expected to already exist (this does not create
 * them), and only complete years (all 12 monthly periods present) are summarized.
 *
 * @param {Object} periodService - Directus ItemsService for period
 * @param {Object} disbursementService - Directus ItemsService for disbursement
 * @param {Object} result - Result object to update
 */
export async function loadFiscalYearDisbursement(periodService, disbursementService, result) {
  try {
    const fiscalYearPeriods = await periodService.readByQuery({
      filter: { type: { _eq: 'Fiscal Year' } },
      fields: ['id', 'fiscal_year'],
      limit: -1,
    });

    for (const fyPeriod of fiscalYearPeriods) {
      // Only summarize complete fiscal years (all 12 monthly periods present).
      const monthlyPeriods = await periodService.readByQuery({
        filter: { type: { _eq: 'Monthly' }, fiscal_year: { _eq: fyPeriod.fiscal_year } },
        fields: ['id'],
        limit: -1,
      });
      if (monthlyPeriods.length !== 12) continue;

      // Delete-and-refresh (mirrors summarize_fy_disbursements): clear this fiscal year's existing
      // FY disbursement rows, then recompute, so corrected monthly data is reflected on a re-run.
      // Read the ids (limit: -1) and deleteMany in chunks — deleteByQuery without limit: -1 only
      // removes the default page (QUERY_LIMIT_DEFAULT).
      const existingFy = await disbursementService.readByQuery({
        filter: { period: { _eq: fyPeriod.id } },
        fields: ['id'],
        limit: -1,
      });

      // Read the fiscal year's monthly disbursements — both the guard below and the input to the
      // recompute. amount is a decimal column, which pg returns as a STRING — coerce before summing,
      // or `+=` concatenates ("100.00200.00") and the row fails to insert as numeric.
      const monthlyPeriodIds = monthlyPeriods.map((p) => p.id);
      const monthly = await disbursementService.readByQuery({
        filter: { period: { _in: monthlyPeriodIds } },
        fields: ['location', 'commodity', 'fund', 'amount'],
        limit: -1,
      });

      // Don't delete-and-refresh a fiscal year that has NO monthly disbursement rows to recompute
      // from. Older years can exist as FY-only totals — e.g. backfilled directly from NRRD, which
      // carries pre-FY2015 history only at fiscal-year grain. Those years still have the 12 monthly
      // PERIOD rows (so they pass the completeness gate above) but zero monthly DISBURSEMENT rows, so
      // the delete below would wipe their FY totals with nothing to rebuild from. Leave them intact.
      if (monthly.length === 0) continue;

      // A complete fiscal year that has no FY rows yet is one whose final month was just processed
      // (not merely a refresh of an already-summarized year). Record it so updateDatasetMetadata can
      // stamp the yearly dataset_metadata row — its coverage ends at this fiscal year's end.
      if (existingFy.length === 0) {
        result.fiscalYearsCompleted = result.fiscalYearsCompleted || [];
        result.fiscalYearsCompleted.push(fyPeriod.fiscal_year);
      }

      for (const batch of chunk(existingFy.map((r) => r.id), INSERT_CHUNK_SIZE)) {
        await disbursementService.deleteMany(batch);
        await yieldToEventLoop();
      }

      // Aggregate the fiscal year's monthly disbursements by location + commodity + fund.

      const aggregate = new Map();
      for (const d of monthly) {
        const key = `${d.location}:${d.commodity}:${d.fund}`;
        const amt = Number(d.amount) || 0;
        if (aggregate.has(key)) {
          aggregate.get(key).amount += amt;
          aggregate.get(key).duplicate_no++;
        } else {
          aggregate.set(key, {
            location: d.location,
            period: fyPeriod.id,
            commodity: d.commodity,
            fund: d.fund,
            amount: amt,
            unit: 'dollars',
            unit_abbr: '$',
            duplicate_no: 1,
          });
        }
      }

      for (const batch of chunk([...aggregate.values()], INSERT_CHUNK_SIZE)) {
        try {
          await disbursementService.createMany(batch);
          result.disbursementsCreated += batch.length;
        } catch (error) {
          result.errors.push({ type: 'fiscal_year_disbursement_insert', message: error.message });
        }
        await yieldToEventLoop();
      }
    }
  } catch (error) {
    result.errors.push({
      type: 'fiscal_year_disbursement_load',
      message: error.message,
    });
  }
}
