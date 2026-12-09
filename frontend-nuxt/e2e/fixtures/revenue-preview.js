// Fixtures for the Revenue dataset page (DatasetView + RevenuePreview).
// One page, all three grains via the in-page Period selector (Monthly / Calendar Year /
// Fiscal Year). Revenue is single-unit (dollars) → currency values, multi-series chart,
// and a "Not tied to a commodity" group. scope/publication are intentionally EMPTY so the
// DatasetView section-header gating can be asserted (headers absent here, present on production).

const endpointChart = (title) => ({
  id: 'rev-chart-1',
  title,
  data_source_type: 'endpoint',
  endpoint_url: '/charts/revenue/pivot',
  reacts_to_filters: true,
  chart_type: 'line',
  height: 380,
  show_legend: true,
})

export const revenuePage = {
  __typename: 'pages',
  id: 'rev-page',
  title: 'Revenue',
  slug: 'revenue-by-commodity',
  url: '/revenue-data/revenue-by-commodity',
  hero_image: null,
  hero_title: null,
  page_blocks: [],
  sidebar_blocks: [],
  parent: null,
  meta_title: null,
  meta_description: null,
  dataset_metadata: {
    id: 'rev-meta',
    name: 'Revenue',
    description: '<p>Revenue ONRR collected from natural resource extraction.</p>',
    update_frequency: 'Monthly, ~3-4 months in arrears',
    formats: ['CSV', 'XLSX', 'API'],
    coverage_start: '2003-01-01',
    coverage_end: '2025-01-01',
    publisher: 'Office of Natural Resources Revenue',
    related_links: [],
    about: null,
    sections: [], // no sections → the "Scope"/"Data publication" headers should NOT render
    preview_component: null,
    source_collection: 'revenue',
    export_filter: { period: { type: { _eq: 'Fiscal Year' } } },
    files: [],
    terms: [],
    charts: [endpointChart('Revenue by year and commodity')],
  },
}

export function revenueOptions(period) {
  const periodType = period === 'monthly' ? 'Monthly' : period === 'calendar-year' ? 'Calendar Year' : 'Fiscal Year'
  return {
    periodType,
    years: [2022, 2023, 2024],
    landTypes: ['Federal offshore', 'Federal onshore', 'Native American'],
    revenueTypes: ['Bonus', 'Rents', 'Royalties'],
    products: ['Oil', 'Gas', 'Coal'],
    regions: ['Gulf of America', 'New Mexico', 'Wyoming'],
  }
}

const flatGroup = (key, y) => ({
  key,
  total: Object.values(y).reduce((a, b) => a + b, 0),
  recordCount: Object.keys(y).length,
  byYear: { ...y },
})

// Group labels per breakout dimension, already in the endpoint's order: revenue_type (the
// default) and commodity rank by total (desc), so the list is total-desc; county sorts by
// state then county. The preview trusts server order by default, so the mock returns them so.
function revGroupsFor(dim) {
  switch (dim) {
    case 'commodity':
      return ['Oil', 'Gas', 'Not tied to a commodity']
    case 'county':
      return ['Alabama, Baldwin County', 'Alabama, Mobile County', 'Texas, Andrews County', '(Not specified)']
    case 'revenue_type':
    default:
      return ['Royalties', 'Rents', 'Bonus']
  }
}

// Single mutually-exclusive group-by dimension (default revenue_type when no ?breakout=). Annual
// grains are a flat table (one row per dimension value); Monthly adds month detail per group.
export function revenuePivot(period, breakout = '') {
  const dim = breakout || 'revenue_type'
  const labels = revGroupsFor(dim)

  if (period === 'monthly') {
    const years = [2023, 2024]
    const groups = labels.map((key, i) => {
      const base = (labels.length - i) * 500000 // index 0 largest → list order is total-desc
      return {
        key,
        total: base * 4,
        recordCount: 4,
        byYear: { 2023: base * 2, 2024: base * 2 },
        months: [
          { month: 1, monthName: 'January', byYear: { 2023: base, 2024: base }, total: base * 2 },
          { month: 9, monthName: 'September', byYear: { 2023: base, 2024: base }, total: base * 2 },
        ],
      }
    })
    const grandTotal = groups.reduce((a, g) => a + g.total, 0)
    return { groupBy: dim, breakout: dim, periodType: 'Monthly', years, groups, grandTotal, recordCount: groups.length * 4 }
  }

  const periodType = period === 'calendar-year' ? 'Calendar Year' : 'Fiscal Year'
  const years = [2022, 2023, 2024]
  const groups = labels.map((key, i) => {
    const base = (labels.length - i) * 100000000 // index 0 largest → list order is total-desc
    return flatGroup(key, { 2022: base, 2023: base + 10000000, 2024: base + 20000000 })
  })
  const grandTotal = groups.reduce((a, g) => a + g.total, 0)
  return { groupBy: dim, breakout: dim, periodType, years, groups, grandTotal, recordCount: groups.length * 3 }
}

export const revenueCount = { data: [{ count: { id: 51000 } }] }
