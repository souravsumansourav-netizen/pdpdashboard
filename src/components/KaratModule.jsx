import React, { useEffect, useMemo, useState } from 'react';
import { supabase } from '../config/supabaseClient';
import { exportToCSV } from '../utils/exportUtils';
import './KaratModule.css';

// Karat comes from the product code logic (digits 1-2 of the base SKU, see
// supabase/migrations/*karat*). The DB keeps per-month totals in karat_monthly_metrics.
const KARAT_ORDER = ['18KT', '22KT', '9KT', '14KT', '10KT', '24KT', 'Platinum', 'Silver'];
const ALWAYS_SHOWN = ['18KT', '22KT', '9KT', '14KT'];
const EXCLUDED = ['Coin', 'Gift Card', 'Unclassified'];
const PAGE_SIZE = 1000;
const BELOW_50K_BANDS = ['Below 25k', '25k-50k'];
// Keys match public.price_point() in the database.
const PRICE_POINTS = [
  { key: 'Under 10k', label: 'Under ₹10k' },
  { key: '10k-25k', label: '₹10k–25k' },
  { key: '25k-35k', label: '₹25k–35k' },
  { key: '35k-50k', label: '₹35k–50k' },
];

const fmtNum = (n) => new Intl.NumberFormat('en-IN').format(n || 0);

const growth = (cur, cmp) => (cmp > 0 ? (cur - cmp) / cmp : null);

const fmtGrowth = (g, cur) => {
  if (g === null) return cur > 0 ? 'New' : '—';
  return `${Math.round(g * 100)}%`;
};

const growthClass = (g) => (g === null ? '' : g >= 0 ? 'pos' : 'neg');

const monthLabel = (d) => {
  const dt = new Date(`${d}T00:00:00`);
  const base = dt.toLocaleString('en-US', { month: 'short', year: 'numeric' });
  return dt.getDate() === 1 ? base : `${base} (${dt.getDate()})`;
};

const shiftYear = (d, years) => {
  const [y, m, day] = d.split('-').map(Number);
  return `${String(y + years).padStart(4, '0')}-${String(m).padStart(2, '0')}-${String(day).padStart(2, '0')}`;
};

const endOfMonth = (d) => {
  const [y, m] = d.split('-').map(Number);
  const last = new Date(Date.UTC(y, m, 0)).getUTCDate();
  return `${y}-${String(m).padStart(2, '0')}-${String(last).padStart(2, '0')}`;
};

const periodLabel = (from, to) => (from === to ? monthLabel(from) : `${monthLabel(from)} – ${monthLabel(to)}`);

export const KaratModule = () => {
  const [rows, setRows] = useState([]);
  const [priceRows, setPriceRows] = useState([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState(null);

  const [platform, setPlatform] = useState('combined');
  const [curFrom, setCurFrom] = useState('');
  const [curTo, setCurTo] = useState('');
  const [compareMode, setCompareMode] = useState('lastYear'); // lastYear | previous | custom
  const [cmpFrom, setCmpFrom] = useState('');
  const [cmpTo, setCmpTo] = useState('');

  useEffect(() => {
    const fetchAll = async (table, columns, orderBy) => {
      const all = [];
      let start = 0;
      while (true) {
        let query = supabase.from(table).select(columns);
        orderBy.forEach(col => { query = query.order(col, { ascending: true }); });
        const { data, error: dbError } = await query.range(start, start + PAGE_SIZE - 1);
        if (dbError) throw dbError;
        all.push(...data);
        if (data.length < PAGE_SIZE) break;
        start += PAGE_SIZE;
      }
      return all;
    };

    const load = async () => {
      try {
        const [karatData, priceData] = await Promise.all([
          fetchAll('karat_monthly_metrics', 'upload_date, platform, karat, price_band, cart_adds, fis_users',
            ['upload_date', 'platform', 'karat', 'price_band']),
          fetchAll('price_point_monthly_metrics', 'upload_date, platform, price_point, cart_adds, fis_users',
            ['upload_date', 'platform', 'price_point']),
        ]);
        setRows(karatData);
        setPriceRows(priceData);
      } catch (err) {
        setError(err.message);
      } finally {
        setLoading(false);
      }
    };
    load();
  }, []);

  const dates = useMemo(() => [...new Set(rows.map(r => r.upload_date))].sort(), [rows]);

  // Default: latest 3 months vs the same months last year.
  useEffect(() => {
    if (dates.length === 0 || curFrom) return;
    const firstOfMonths = dates.filter(d => d.endsWith('-01'));
    const pool = firstOfMonths.length >= 3 ? firstOfMonths : dates;
    setCurTo(pool[pool.length - 1]);
    setCurFrom(pool[Math.max(0, pool.length - 3)]);
  }, [dates, curFrom]);

  // Resolve comparison range (inclusive upload_date bounds).
  const [cmpStart, cmpEnd] = useMemo(() => {
    if (!curFrom || !curTo) return ['', ''];
    if (compareMode === 'lastYear') return [shiftYear(curFrom, -1), endOfMonth(shiftYear(curTo, -1))];
    if (compareMode === 'previous') {
      const iFrom = dates.indexOf(curFrom);
      const iTo = dates.indexOf(curTo);
      const len = iTo - iFrom + 1;
      const s = Math.max(0, iFrom - len);
      const e = iFrom - 1;
      if (e < 0) return ['', ''];
      return [dates[s], dates[e]];
    }
    return [cmpFrom, cmpTo];
  }, [compareMode, curFrom, curTo, cmpFrom, cmpTo, dates]);

  const buildTable = (rowFilter) => {
    const agg = {};
    const add = (karat, key, r) => {
      if (!agg[karat]) agg[karat] = { karat, ca_cur: 0, ca_cmp: 0, fis_cur: 0, fis_cmp: 0 };
      agg[karat][`ca_${key}`] += Number(r.cart_adds) || 0;
      agg[karat][`fis_${key}`] += Number(r.fis_users) || 0;
    };
    const cmpMonths = new Set();
    rows.forEach(r => {
      if (r.platform !== platform || !rowFilter(r)) return;
      if (curFrom && curTo && r.upload_date >= curFrom && r.upload_date <= curTo) add(r.karat, 'cur', r);
      if (cmpStart && cmpEnd && r.upload_date >= cmpStart && r.upload_date <= cmpEnd) {
        add(r.karat, 'cmp', r);
        cmpMonths.add(r.upload_date);
      }
    });

    const main = KARAT_ORDER
      .filter(k => ALWAYS_SHOWN.includes(k) || (agg[k] && (agg[k].ca_cur || agg[k].ca_cmp || agg[k].fis_cur || agg[k].fis_cmp)))
      .map(k => agg[k] || { karat: k, ca_cur: 0, ca_cmp: 0, fis_cur: 0, fis_cmp: 0 });

    const total = main.reduce((t, r) => ({
      karat: 'Total (Jewellery)',
      ca_cur: t.ca_cur + r.ca_cur, ca_cmp: t.ca_cmp + r.ca_cmp,
      fis_cur: t.fis_cur + r.fis_cur, fis_cmp: t.fis_cmp + r.fis_cmp,
    }), { karat: 'Total (Jewellery)', ca_cur: 0, ca_cmp: 0, fis_cur: 0, fis_cmp: 0 });

    const excluded = EXCLUDED.map(k => agg[k]).filter(Boolean);
    return { main, total, excluded, hasCompareData: cmpMonths.size > 0 };
  };

  // eslint-disable-next-line react-hooks/exhaustive-deps
  const table = useMemo(() => buildTable(() => true), [rows, platform, curFrom, curTo, cmpStart, cmpEnd]);
  // eslint-disable-next-line react-hooks/exhaustive-deps
  const below50k = useMemo(() => buildTable(r => BELOW_50K_BANDS.includes(r.price_band)), [rows, platform, curFrom, curTo, cmpStart, cmpEnd]);

  // Sub 50k jewellery split by price point; rows use the same shape as the karat tables.
  const pricePoints = useMemo(() => {
    const empty = (karat) => ({ karat, ca_cur: 0, ca_cmp: 0, fis_cur: 0, fis_cmp: 0 });
    const byKey = Object.fromEntries(PRICE_POINTS.map(p => [p.key, empty(p.label)]));
    const total = empty('Sub ₹50k total');
    const add = (r, period) => {
      [byKey[r.price_point], total].forEach(t => {
        t[`ca_${period}`] += Number(r.cart_adds) || 0;
        t[`fis_${period}`] += Number(r.fis_users) || 0;
      });
    };
    priceRows.forEach(r => {
      if (r.platform !== platform || !byKey[r.price_point]) return;
      if (curFrom && curTo && r.upload_date >= curFrom && r.upload_date <= curTo) add(r, 'cur');
      if (cmpStart && cmpEnd && r.upload_date >= cmpStart && r.upload_date <= cmpEnd) add(r, 'cmp');
    });
    return { main: PRICE_POINTS.map(p => byKey[p.key]), total };
  }, [priceRows, platform, curFrom, curTo, cmpStart, cmpEnd]);

  // Share of jewellery add-to-cart (current period) whose price is known.
  const priceCoverage = useMemo(() => {
    let tot = 0, known = 0;
    rows.forEach(r => {
      if (r.platform !== platform || EXCLUDED.includes(r.karat)) return;
      if (!(curFrom && curTo && r.upload_date >= curFrom && r.upload_date <= curTo)) return;
      const ca = Number(r.cart_adds) || 0;
      tot += ca;
      if (r.price_band !== 'Unknown') known += ca;
    });
    return tot > 0 ? known / tot : null;
  }, [rows, platform, curFrom, curTo]);

  const curLabel = curFrom && curTo ? periodLabel(curFrom, curTo) : '';
  const cmpLabel = cmpStart && cmpEnd
    ? (compareMode === 'lastYear' ? periodLabel(curFrom, curTo).replace(/\d{4}/g, y => String(Number(y) - 1)) : periodLabel(cmpStart, cmpEnd))
    : '—';

  const handleExport = () => {
    const data = [
      ...table.main, table.total,
      { karat: '' },
      { karat: 'Jewellery below 50k' },
      ...below50k.main, { ...below50k.total, karat: 'Total (Below 50k)' },
      { karat: '' },
      { karat: 'Sub 50k by price point' },
      ...pricePoints.main.map((r, i) => ({ ...r, karat: PRICE_POINTS[i].key })),
      { ...pricePoints.total, karat: 'Sub 50k total' },
    ];
    exportToCSV(data, [
      { header: 'Karat (No coins)', accessor: 'karat' },
      { header: `Added to Cart ${curLabel}`, accessor: 'ca_cur' },
      { header: `Added to Cart ${cmpLabel}`, accessor: 'ca_cmp' },
      { header: '% Growth (ATC)', accessor: r => (r.ca_cur === undefined ? '' : fmtGrowth(growth(r.ca_cur, r.ca_cmp), r.ca_cur)) },
      { header: `Find in Store ${curLabel}`, accessor: 'fis_cur' },
      { header: `Find in Store ${cmpLabel}`, accessor: 'fis_cmp' },
      { header: '% Growth (FIS)', accessor: r => (r.fis_cur === undefined ? '' : fmtGrowth(growth(r.fis_cur, r.fis_cmp), r.fis_cur)) },
    ], `karat_performance_${platform}_${curFrom}_${curTo}.csv`);
  };

  const onCurFrom = (v) => { setCurFrom(v); if (curTo && v > curTo) setCurTo(v); };
  const onCurTo = (v) => { setCurTo(v); if (curFrom && v < curFrom) setCurFrom(v); };

  const renderRow = (r, cls = '') => {
    const gCa = growth(r.ca_cur, r.ca_cmp);
    const gFis = growth(r.fis_cur, r.fis_cmp);
    return (
      <tr key={r.karat} className={cls}>
        <td className="karat-name">{r.karat}</td>
        <td>{fmtNum(r.ca_cur)}</td>
        <td>{fmtNum(r.ca_cmp)}</td>
        <td className={`growth ${growthClass(gCa)}`}>{fmtGrowth(gCa, r.ca_cur)}</td>
        <td className="group-start">{fmtNum(r.fis_cur)}</td>
        <td>{fmtNum(r.fis_cmp)}</td>
        <td className={`growth ${growthClass(gFis)}`}>{fmtGrowth(gFis, r.fis_cur)}</td>
      </tr>
    );
  };

  const renderTable = (t, totalLabel, firstCol = 'Karat (No coins)') => (
    <div className="karat-table-wrap">
      <table className="karat-table">
        <thead>
          <tr>
            <th rowSpan={2} className="karat-name">{firstCol}</th>
            <th colSpan={3}>Added to Cart</th>
            <th colSpan={3} className="group-start">Find in Store</th>
          </tr>
          <tr>
            <th>{curLabel}</th>
            <th>{cmpLabel}</th>
            <th>% Growth</th>
            <th className="group-start">{curLabel}</th>
            <th>{cmpLabel}</th>
            <th>% Growth</th>
          </tr>
        </thead>
        <tbody>
          {t.main.map(r => renderRow(r))}
        </tbody>
        <tfoot>
          {renderRow({ ...t.total, karat: totalLabel }, 'total-row')}
        </tfoot>
      </table>
    </div>
  );

  return (
    <div className="karat-module">
      <div className="karat-header">
        <div>
          <h3>Karat Performance — Add to Cart &amp; Find in Store</h3>
          <p className="karat-sub">Karat is read from the product code (first 2 digits of the base SKU). Coins, gold biscuits and gift cards are excluded.</p>
        </div>
        <button className="karat-export" onClick={handleExport} disabled={loading || !curFrom}>Export CSV</button>
      </div>

      {loading ? (
        <div className="karat-empty">Loading karat data...</div>
      ) : error ? (
        <div className="karat-empty error">Could not load karat data: {error}</div>
      ) : dates.length === 0 ? (
        <div className="karat-empty">No monthly data uploaded yet.</div>
      ) : (
        <>
          <div className="karat-filters">
            <label>
              <span>Period from</span>
              <select value={curFrom} onChange={e => onCurFrom(e.target.value)}>
                {dates.map(d => <option key={d} value={d}>{monthLabel(d)}</option>)}
              </select>
            </label>
            <label>
              <span>to</span>
              <select value={curTo} onChange={e => onCurTo(e.target.value)}>
                {dates.map(d => <option key={d} value={d}>{monthLabel(d)}</option>)}
              </select>
            </label>
            <label>
              <span>Compare with</span>
              <select value={compareMode} onChange={e => {
                const mode = e.target.value;
                if (mode === 'custom' && !cmpFrom) { setCmpFrom(cmpStart || dates[0]); setCmpTo(cmpEnd || dates[0]); }
                setCompareMode(mode);
              }}>
                <option value="lastYear">Same period last year</option>
                <option value="previous">Previous period</option>
                <option value="custom">Custom</option>
              </select>
            </label>
            {compareMode === 'custom' && (
              <>
                <label>
                  <span>from</span>
                  <select value={cmpFrom} onChange={e => setCmpFrom(e.target.value)}>
                    {dates.map(d => <option key={d} value={d}>{monthLabel(d)}</option>)}
                  </select>
                </label>
                <label>
                  <span>to</span>
                  <select value={cmpTo} onChange={e => setCmpTo(e.target.value)}>
                    {dates.map(d => <option key={d} value={d}>{monthLabel(d)}</option>)}
                  </select>
                </label>
              </>
            )}
            <label>
              <span>Platform</span>
              <select value={platform} onChange={e => setPlatform(e.target.value)}>
                <option value="combined">Combined</option>
                <option value="web">Web</option>
                <option value="app">App</option>
              </select>
            </label>
          </div>

          {!table.hasCompareData && (
            <div className="karat-warning">No uploaded data for the comparison period ({cmpLabel}). Growth can't be calculated.</div>
          )}

          {renderTable(table, 'Total (Jewellery)')}

          {table.excluded.length > 0 && (
            <div className="karat-excluded">
              <span>Not included above:</span>
              {table.excluded.map(r => (
                <span key={r.karat} className="chip">
                  {r.karat === 'Coin' ? 'Coins & biscuits' : r.karat === 'Unclassified' ? 'Karat unknown' : 'Gift cards'}
                  {' '}— ATC {fmtNum(r.ca_cur)} / {fmtNum(r.ca_cmp)}, FIS {fmtNum(r.fis_cur)} / {fmtNum(r.fis_cmp)}
                </span>
              ))}
            </div>
          )}

          <div className="karat-subsection">
            <h4>Jewellery below ₹50k</h4>
            <p className="karat-sub">
              Price = average selling price (revenue ÷ purchases), same month if the product sold that month, otherwise its average across all months.
              {priceCoverage !== null && ` Price is known for ${Math.round(priceCoverage * 100)}% of jewellery add-to-cart in this period; products that never sold are left out.`}
            </p>
            {renderTable(below50k, 'Total (Below ₹50k)')}
          </div>

          <div className="karat-subsection">
            <h4>Sub ₹50k jewellery by price point</h4>
            <p className="karat-sub">Same products and prices as the table above, split by price instead of karat.</p>
            {renderTable(pricePoints, 'Sub ₹50k total', 'Price point')}
          </div>
        </>
      )}
    </div>
  );
};
