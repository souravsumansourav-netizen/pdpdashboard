import { supabase } from '../config/supabaseClient';

// Rebuild karat_monthly_metrics for one upload date (one platform per call to stay
// under the API statement timeout). Clears the date if it has no product rows.
export const refreshKaratMonth = async (date) => {
  // Average selling prices for this month first (used for price bands).
  const { error: priceError } = await supabase.rpc('refresh_product_price_month', { p_date: date });
  if (priceError) throw new Error(`Price refresh failed for ${date}: ${priceError.message}`);

  for (const platform of ['combined', 'web', 'app']) {
    const { error } = await supabase.rpc('refresh_karat_month', { p_date: date, p_platform: platform });
    if (error) throw new Error(`Karat metrics refresh failed for ${date} (${platform}): ${error.message}`);
  }
};

export const refreshAllKaratMonths = async (onProgress) => {
  try {
    const { data, error } = await supabase.from('karat_monthly_metrics').select('upload_date').eq('platform', 'combined');
    if (error) throw error;
    const dates = [...new Set(data.map(d => d.upload_date))].sort();
    for (let i = 0; i < dates.length; i++) {
      onProgress(`Re-classifying karat for uploaded months (${i + 1}/${dates.length})...`);
      await refreshKaratMonth(dates[i]);
    }
    return '';
  } catch (err) {
    console.error(err);
    return ` (Warning: karat metrics not refreshed: ${err.message})`;
  }
};
