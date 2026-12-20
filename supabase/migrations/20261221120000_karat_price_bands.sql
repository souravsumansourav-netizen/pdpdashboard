-- Price bands for the karat summary.
-- There is no list price in the data, so a product's price is its average
-- selling price: revenue / purchases. Same-month price is used when the product
-- sold that month, otherwise its average across all uploaded months. Products
-- that never sold get price band 'Unknown'.

-- 1. Per-month sales of each product (combined platform, only rows with sales).
CREATE TABLE IF NOT EXISTS public.product_price_monthly (
  upload_date        date NOT NULL,
  product_identifier text NOT NULL,
  purchases          bigint NOT NULL,
  revenue            numeric NOT NULL,
  PRIMARY KEY (upload_date, product_identifier)
);
CREATE INDEX IF NOT EXISTS idx_product_price_monthly_product
  ON public.product_price_monthly (product_identifier);
ALTER TABLE public.product_price_monthly ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Read product price monthly" ON public.product_price_monthly;
CREATE POLICY "Read product price monthly" ON public.product_price_monthly FOR SELECT USING (true);
GRANT SELECT ON public.product_price_monthly TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.price_band(p numeric)
RETURNS text LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT CASE
    WHEN p IS NULL OR p <= 0 THEN 'Unknown'
    WHEN p < 25000  THEN 'Below 25k'
    WHEN p < 50000  THEN '25k-50k'
    WHEN p < 100000 THEN '50k-1L'
    ELSE '1L+'
  END
$$;

-- 2. Summary table gets a price_band dimension.
ALTER TABLE public.karat_monthly_metrics ADD COLUMN IF NOT EXISTS price_band text NOT NULL DEFAULT 'Unknown';
ALTER TABLE public.karat_monthly_metrics DROP CONSTRAINT IF EXISTS karat_monthly_metrics_pkey;
ALTER TABLE public.karat_monthly_metrics ADD PRIMARY KEY (upload_date, platform, karat, price_band);

-- 3. Refresh: price table for the month first (combined platform), then the summary.
CREATE OR REPLACE FUNCTION public.refresh_product_price_month(p_date date)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  DELETE FROM public.product_price_monthly WHERE upload_date = p_date;
  INSERT INTO public.product_price_monthly (upload_date, product_identifier, purchases, revenue)
  SELECT upload_date, product_identifier, sum(purchases), sum(revenue)
  FROM public.product_metrics
  WHERE upload_date = p_date AND platform = 'combined'
    AND coalesce(purchases, 0) > 0 AND coalesce(revenue, 0) > 0
  GROUP BY 1, 2;
END;
$$;
GRANT EXECUTE ON FUNCTION public.refresh_product_price_month(date) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.refresh_karat_month(p_date date, p_platform text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  DELETE FROM public.karat_monthly_metrics
  WHERE upload_date = p_date AND (p_platform IS NULL OR platform = p_platform);

  INSERT INTO public.karat_monthly_metrics
    (upload_date, platform, karat, price_band, cart_adds, fis_users, views, purchases, products)
  SELECT
    pm.upload_date,
    pm.platform,
    public.classify_product_karat(pm.product_identifier, pm.category, tk.karat) AS karat,
    public.price_band(coalesce(
      sm.revenue / nullif(sm.purchases, 0),
      lt.revenue / nullif(lt.purchases, 0)
    )) AS price_band,
    sum(coalesce(pm.cart_adds, 0)),
    sum(coalesce(pm.fis_users, 0)),
    sum(coalesce(pm.views, 0)),
    sum(coalesce(pm.purchases, 0)),
    count(*)
  FROM public.product_metrics pm
  LEFT JOIN public.sku_title_karat tk ON tk.n = public.normalize_product_name(pm.product_identifier)
  LEFT JOIN public.product_price_monthly sm
    ON sm.upload_date = pm.upload_date AND sm.product_identifier = pm.product_identifier
  LEFT JOIN (
    SELECT product_identifier, sum(purchases) AS purchases, sum(revenue) AS revenue
    FROM public.product_price_monthly
    GROUP BY product_identifier
  ) lt ON lt.product_identifier = pm.product_identifier
  WHERE pm.upload_date = p_date AND (p_platform IS NULL OR pm.platform = p_platform)
  GROUP BY 1, 2, 3, 4;
END;
$$;

-- 4. Backfill: prices for every month first (lifetime averages need all months), then summaries.
DO $$
DECLARE d date;
BEGIN
  FOR d IN SELECT DISTINCT upload_date FROM public.product_metrics ORDER BY 1 LOOP
    PERFORM public.refresh_product_price_month(d);
  END LOOP;
  FOR d IN SELECT DISTINCT upload_date FROM public.product_metrics ORDER BY 1 LOOP
    PERFORM public.refresh_karat_month(d);
  END LOOP;
END $$;
