-- Pre-aggregated karat totals per upload_date and platform, so the dashboard
-- query reads a few hundred rows instead of scanning product_metrics.

-- Karat for one product name (SKU title match first, then name keywords).
CREATE OR REPLACE FUNCTION public.classify_product_karat(p_name text, p_category text, p_title_karat text)
RETURNS text LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT CASE
    WHEN p_title_karat IS NOT NULL THEN p_title_karat
    WHEN p_category ILIKE 'coin%' OR public.normalize_product_name(p_name) LIKE '%coin%' THEN 'Coin'
    WHEN public.normalize_product_name(p_name) LIKE '%gift card%' THEN 'Gift Card'
    WHEN substring(public.normalize_product_name(p_name) FROM '(?:^|[^0-9])(9|10|14|18|22|24)\s*(?:kt|k|karat|carat)\y') IS NOT NULL
      THEN substring(public.normalize_product_name(p_name) FROM '(?:^|[^0-9])(9|10|14|18|22|24)\s*(?:kt|k|karat|carat)\y') || 'KT'
    WHEN public.normalize_product_name(p_name) LIKE '%platinum%' THEN 'Platinum'
    WHEN public.normalize_product_name(p_name) LIKE '%silver%' THEN 'Silver'
    ELSE 'Unclassified'
  END
$$;

CREATE TABLE IF NOT EXISTS public.karat_monthly_metrics (
  upload_date date NOT NULL,
  platform    text NOT NULL,
  karat       text NOT NULL,
  cart_adds   bigint NOT NULL DEFAULT 0,
  fis_users   bigint NOT NULL DEFAULT 0,
  views       bigint NOT NULL DEFAULT 0,
  purchases   bigint NOT NULL DEFAULT 0,
  products    int NOT NULL DEFAULT 0,
  PRIMARY KEY (upload_date, platform, karat)
);

ALTER TABLE public.karat_monthly_metrics ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Read karat monthly metrics" ON public.karat_monthly_metrics;
CREATE POLICY "Read karat monthly metrics" ON public.karat_monthly_metrics FOR SELECT USING (true);
GRANT SELECT ON public.karat_monthly_metrics TO anon, authenticated;

-- Rebuild the summary for one upload_date (all platforms). Called after a
-- monthly upload or delete; if the date has no product rows it just clears it.
CREATE OR REPLACE FUNCTION public.refresh_karat_month(p_date date)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  DELETE FROM public.karat_monthly_metrics WHERE upload_date = p_date;

  INSERT INTO public.karat_monthly_metrics (upload_date, platform, karat, cart_adds, fis_users, views, purchases, products)
  SELECT
    pm.upload_date,
    pm.platform,
    public.classify_product_karat(pm.product_identifier, pm.category, tk.karat) AS karat,
    sum(coalesce(pm.cart_adds, 0)),
    sum(coalesce(pm.fis_users, 0)),
    sum(coalesce(pm.views, 0)),
    sum(coalesce(pm.purchases, 0)),
    count(*)
  FROM public.product_metrics pm
  LEFT JOIN public.sku_title_karat tk ON tk.n = public.normalize_product_name(pm.product_identifier)
  WHERE pm.upload_date = p_date
  GROUP BY 1, 2, 3;
END;
$$;
GRANT EXECUTE ON FUNCTION public.refresh_karat_month(date) TO anon, authenticated;

-- Initial backfill for every month already uploaded.
DO $$
DECLARE d date;
BEGIN
  FOR d IN SELECT DISTINCT upload_date FROM public.category_metrics ORDER BY 1 LOOP
    PERFORM public.refresh_karat_month(d);
  END LOOP;
END $$;

-- Dashboard query: two periods, read from the summary table.
DROP FUNCTION IF EXISTS public.get_karat_metrics(date, date, date, date, text);
CREATE FUNCTION public.get_karat_metrics(
  p_current_start date,
  p_current_end   date,
  p_compare_start date,
  p_compare_end   date,
  p_platform      text DEFAULT 'combined'
)
RETURNS TABLE (
  karat             text,
  sort_order        int,
  cart_adds_current bigint,
  cart_adds_compare bigint,
  fis_current       bigint,
  fis_compare       bigint
)
LANGUAGE sql STABLE AS $$
  SELECT
    k.karat,
    coalesce((SELECT min(c.sort_order) FROM public.jewellery_karat_codes c WHERE c.karat_group = k.karat), 99)::int,
    sum(CASE WHEN k.upload_date BETWEEN p_current_start AND p_current_end THEN k.cart_adds ELSE 0 END)::bigint,
    sum(CASE WHEN k.upload_date BETWEEN p_compare_start AND p_compare_end THEN k.cart_adds ELSE 0 END)::bigint,
    sum(CASE WHEN k.upload_date BETWEEN p_current_start AND p_current_end THEN k.fis_users ELSE 0 END)::bigint,
    sum(CASE WHEN k.upload_date BETWEEN p_compare_start AND p_compare_end THEN k.fis_users ELSE 0 END)::bigint
  FROM public.karat_monthly_metrics k
  WHERE k.platform = p_platform
    AND (k.upload_date BETWEEN p_current_start AND p_current_end
      OR k.upload_date BETWEEN p_compare_start AND p_compare_end)
  GROUP BY k.karat
  ORDER BY 2, 1;
$$;
GRANT EXECUTE ON FUNCTION public.get_karat_metrics(date, date, date, date, text) TO anon, authenticated;
