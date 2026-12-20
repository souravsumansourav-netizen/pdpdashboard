import React, { useCallback, useEffect, useState } from 'react';
import { Trash2, RefreshCw } from 'lucide-react';
import { supabase } from '../config/supabaseClient';
import { refreshKaratMonth } from '../utils/karatRefresh';

const PAGE_SIZE = 1000;

// Each mode lists the uploads (grouped by upload_date) and knows which tables
// hold rows for that upload.
const MODES = {
  monthly: {
    listTable: 'category_metrics',
    listColumns: 'upload_date',
    tables: ['category_metrics', 'product_metrics'],
    refreshMaterialView: true,
    title: 'Uploaded Monthly Data',
  },
  weekly: {
    listTable: 'weekly_performance_metrics',
    listColumns: 'upload_date,week_label',
    tables: ['weekly_performance_metrics'],
    refreshMaterialView: false,
    title: 'Uploaded Weekly Data',
  },
};

const countRows = async (table, date) => {
  const { count, error } = await supabase
    .from(table)
    .select('upload_date', { count: 'exact', head: true })
    .eq('upload_date', date);
  if (error) throw error;
  return count || 0;
};

export const UploadedDataManager = ({ mode, refreshKey }) => {
  const config = MODES[mode];
  const [uploads, setUploads] = useState([]);
  const [loading, setLoading] = useState(false);
  const [deleting, setDeleting] = useState(null);
  const [message, setMessage] = useState(null); // { type, text }

  const loadUploads = useCallback(async () => {
    setLoading(true);
    try {
      const byDate = {};
      let start = 0;
      while (true) {
        const { data, error } = await supabase
          .from(config.listTable)
          .select(config.listColumns)
          .order('upload_date', { ascending: false })
          .range(start, start + PAGE_SIZE - 1);
        if (error) throw error;
        data.forEach(r => {
          if (!byDate[r.upload_date]) {
            byDate[r.upload_date] = { upload_date: r.upload_date, week_label: r.week_label || '', rows: 0 };
          }
          byDate[r.upload_date].rows += 1;
        });
        if (data.length < PAGE_SIZE) break;
        start += PAGE_SIZE;
      }
      setUploads(Object.values(byDate).sort((a, b) => b.upload_date.localeCompare(a.upload_date)));
    } catch (err) {
      setMessage({ type: 'error', text: `Could not load uploads: ${err.message}` });
    } finally {
      setLoading(false);
    }
  }, [config]);

  useEffect(() => { loadUploads(); }, [loadUploads, refreshKey]);

  const handleDelete = async (upload) => {
    const label = upload.week_label ? `${upload.upload_date} (${upload.week_label})` : upload.upload_date;
    const ok = window.confirm(
      `Delete ALL data uploaded for ${label}?\n\nTables: ${config.tables.join(', ')}\nThis cannot be undone.`
    );
    if (!ok) return;

    setDeleting(upload.upload_date);
    setMessage({ type: 'info', text: `Deleting ${label}...` });
    try {
      for (const table of config.tables) {
        if (table === 'product_metrics') {
          // Large table: delete one platform at a time to avoid statement timeouts.
          for (const platform of ['combined', 'web', 'app']) {
            const { error } = await supabase.from(table).delete()
              .eq('upload_date', upload.upload_date).eq('platform', platform);
            if (error) throw error;
          }
        }
        const { error } = await supabase.from(table).delete().eq('upload_date', upload.upload_date);
        if (error) throw error;
      }

      // Supabase returns no error when Row Level Security silently blocks a delete,
      // so confirm the rows are actually gone.
      const remaining = {};
      for (const table of config.tables) {
        const n = await countRows(table, upload.upload_date);
        if (n > 0) remaining[table] = n;
      }
      if (Object.keys(remaining).length > 0) {
        const detail = Object.entries(remaining).map(([t, n]) => `${t}: ${n} rows`).join(', ');
        throw new Error(
          `Delete was blocked by the database (${detail} still present). ` +
          'Add a DELETE policy for these tables in Supabase (see delete_policies.sql).'
        );
      }

      if (mode === 'monthly') {
        await refreshKaratMonth(upload.upload_date);
      }

      if (config.refreshMaterialView) {
        const { error: refreshError } = await supabase.rpc('refresh_material_metrics');
        if (refreshError && refreshError.code !== '42883') {
          console.warn('Failed to refresh materialized view:', refreshError);
        }
      }

      setMessage({ type: 'success', text: `Deleted all data for ${label}.` });
    } catch (err) {
      console.error(err);
      setMessage({ type: 'error', text: err.message || 'Delete failed' });
    } finally {
      setDeleting(null);
      loadUploads();
    }
  };

  return (
    <div className="data-manager">
      <div className="data-manager-header">
        <h3>{config.title}</h3>
        <button className="icon-btn" onClick={loadUploads} disabled={loading} title="Refresh list">
          <RefreshCw size={16} className={loading ? 'spin' : ''} />
        </button>
      </div>

      {message && <div className={`data-manager-msg ${message.type}`}>{message.text}</div>}

      {uploads.length === 0 && !loading ? (
        <p className="data-manager-empty">No uploaded data found.</p>
      ) : (
        <table className="data-manager-table">
          <thead>
            <tr>
              <th>{mode === 'weekly' ? 'Week Start Date' : 'Period Date'}</th>
              {mode === 'weekly' && <th>Week Label</th>}
              <th>Category Rows</th>
              <th></th>
            </tr>
          </thead>
          <tbody>
            {uploads.map(u => (
              <tr key={u.upload_date}>
                <td>{u.upload_date}</td>
                {mode === 'weekly' && <td>{u.week_label}</td>}
                <td>{u.rows}</td>
                <td className="actions">
                  <button
                    className="delete-btn"
                    onClick={() => handleDelete(u)}
                    disabled={deleting !== null}
                  >
                    <Trash2 size={14} />
                    {deleting === u.upload_date ? 'Deleting...' : 'Delete'}
                  </button>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  );
};
