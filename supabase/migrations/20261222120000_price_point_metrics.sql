-- Add to Cart and Find in Store by price point (jewellery only: coins, gift
-- cards and products of unknown karat are left out, as in the karat tables).
-- Kept apart from karat_monthly_metrics so existing readers are unaffected.
-- Prices use the same rule as price_band: revenue / purchases, same month when
-- the product sold, otherwise its average across all uploaded months.

CREATE TABLE IF NOT EXISTS public.price_point_monthly_metrics (
  upload_date date NOT NULL,
  platform    text NOT NULL,
  price_point text NOT NULL,
  cart_adds   bigint NOT NULL DEFAULT 0,
  fis_users   bigint NOT NULL DEFAULT 0,
  products    int NOT NULL DEFAULT 0,
  PRIMARY KEY (upload_date, platform, price_point)
);
ALTER TABLE public.price_point_monthly_metrics ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Read price point monthly metrics" ON public.price_point_monthly_metrics;
CREATE POLICY "Read price point monthly metrics" ON public.price_point_monthly_metrics FOR SELECT USING (true);
GRANT SELECT ON public.price_point_monthly_metrics TO anon, authenticated;

-- Lower bound is included: exactly 10,000 falls in '10k-25k'.
CREATE OR REPLACE FUNCTION public.price_point(p numeric)
RETURNS text LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT CASE
    WHEN p IS NULL OR p <= 0 THEN 'Unknown'
    WHEN p < 10000 THEN 'Under 10k'
    WHEN p < 25000 THEN '10k-25k'
    WHEN p < 35000 THEN '25k-35k'
    WHEN p < 50000 THEN '35k-50k'
    ELSE '50k+'
  END
$$;

-- Same signature as before; now fills both summary tables from one scan.
CREATE OR REPLACE FUNCTION public.refresh_karat_month(p_date date, p_platform text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  DELETE FROM public.karat_monthly_metrics
  WHERE upload_date = p_date AND (p_platform IS NULL OR platform = p_platform);
  DELETE FROM public.price_point_monthly_metrics
  WHERE upload_date = p_date AND (p_platform IS NULL OR platform = p_platform);

  WITH base AS MATERIALIZED (
    SELECT
      pm.upload_date,
      pm.platform,
      public.classify_product_karat(pm.product_identifier, pm.category, tk.karat) AS karat,
      coalesce(
        sm.revenue / nullif(sm.purchases, 0),
        lt.revenue / nullif(lt.purchases, 0)
      ) AS price,
      coalesce(pm.cart_adds, 0) AS cart_adds,
      coalesce(pm.fis_users, 0) AS fis_users,
      coalesce(pm.views, 0)     AS views,
      coalesce(pm.purchases, 0) AS purchases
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
  ),
  karat_ins AS (
    INSERT INTO public.karat_monthly_metrics
      (upload_date, platform, karat, price_band, cart_adds, fis_users, views, purchases, products)
    SELECT b.upload_date, b.platform, b.karat, public.price_band(b.price),
           sum(b.cart_adds), sum(b.fis_users), sum(b.views), sum(b.purchases), count(*)
    FROM base b
    GROUP BY 1, 2, 3, 4
  )
  INSERT INTO public.price_point_monthly_metrics
    (upload_date, platform, price_point, cart_adds, fis_users, products)
  SELECT b.upload_date, b.platform, public.price_point(b.price),
         sum(b.cart_adds), sum(b.fis_users), count(*)
  FROM base b
  WHERE b.karat NOT IN ('Coin', 'Gift Card', 'Unclassified')
  GROUP BY 1, 2, 3;
END;
$$;

DO $$
DECLARE d date;
BEGIN
  FOR d IN SELECT DISTINCT upload_date FROM public.product_metrics ORDER BY 1 LOOP
    PERFORM public.refresh_karat_month(d);
  END LOOP;
END $$;
