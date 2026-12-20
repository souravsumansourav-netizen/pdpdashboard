-- Precomputed product-title -> karat lookup (from sku_attribute_master) so
-- get_karat_metrics does one hash join instead of a lookup per product.

CREATE MATERIALIZED VIEW IF NOT EXISTS public.sku_title_karat AS
SELECT DISTINCT ON (n) n, karat
FROM (
  SELECT public.normalize_product_name(attributes->>'TITLE') AS n,
         public.classify_sku_karat(base_sku) AS karat,
         count(*) AS c
  FROM public.sku_attribute_master
  WHERE coalesce(attributes->>'TITLE', '') <> ''
  GROUP BY 1, 2
) t
WHERE karat IS NOT NULL
ORDER BY n, c DESC, karat;

CREATE UNIQUE INDEX IF NOT EXISTS idx_sku_title_karat_n ON public.sku_title_karat (n);
GRANT SELECT ON public.sku_title_karat TO anon, authenticated;

-- Called from the Admin page after the SKU Attribute Master is uploaded.
CREATE OR REPLACE FUNCTION public.refresh_sku_title_karat()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  REFRESH MATERIALIZED VIEW CONCURRENTLY public.sku_title_karat;
END;
$$;
GRANT EXECUTE ON FUNCTION public.refresh_sku_title_karat() TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.get_karat_metrics(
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
  fis_compare       bigint,
  products_current  int,
  products_compare  int
)
LANGUAGE sql STABLE
AS $$
  WITH pm AS (
    SELECT
      product_identifier,
      max(category) AS category,
      sum(CASE WHEN upload_date BETWEEN p_current_start AND p_current_end THEN coalesce(cart_adds, 0) ELSE 0 END) AS ca_c,
      sum(CASE WHEN upload_date BETWEEN p_compare_start AND p_compare_end THEN coalesce(cart_adds, 0) ELSE 0 END) AS ca_p,
      sum(CASE WHEN upload_date BETWEEN p_current_start AND p_current_end THEN coalesce(fis_users, 0) ELSE 0 END) AS fis_c,
      sum(CASE WHEN upload_date BETWEEN p_compare_start AND p_compare_end THEN coalesce(fis_users, 0) ELSE 0 END) AS fis_p,
      bool_or(upload_date BETWEEN p_current_start AND p_current_end) AS in_c,
      bool_or(upload_date BETWEEN p_compare_start AND p_compare_end) AS in_p
    FROM public.product_metrics
    WHERE platform = p_platform
      AND (upload_date BETWEEN p_current_start AND p_current_end
        OR upload_date BETWEEN p_compare_start AND p_compare_end)
    GROUP BY product_identifier
  ),
  names AS (
    SELECT pm.*, public.normalize_product_name(product_identifier) AS n FROM pm
  ),
  classified AS (
    SELECT
      nm.*,
      CASE
        WHEN tk.karat IS NOT NULL THEN tk.karat
        WHEN nm.category ILIKE 'coin%' OR nm.n LIKE '%coin%' THEN 'Coin'
        WHEN nm.n LIKE '%gift card%' THEN 'Gift Card'
        WHEN substring(nm.n FROM '(?:^|[^0-9])(9|10|14|18|22|24)\s*(?:kt|k|karat|carat)\y') IS NOT NULL
          THEN substring(nm.n FROM '(?:^|[^0-9])(9|10|14|18|22|24)\s*(?:kt|k|karat|carat)\y') || 'KT'
        WHEN nm.n LIKE '%platinum%' THEN 'Platinum'
        WHEN nm.n LIKE '%silver%' THEN 'Silver'
        ELSE 'Unclassified'
      END AS karat
    FROM names nm
    LEFT JOIN public.sku_title_karat tk ON tk.n = nm.n
  )
  SELECT
    c.karat,
    coalesce((SELECT min(k.sort_order) FROM public.jewellery_karat_codes k WHERE k.karat_group = c.karat), 99) AS sort_order,
    sum(c.ca_c)::bigint,
    sum(c.ca_p)::bigint,
    sum(c.fis_c)::bigint,
    sum(c.fis_p)::bigint,
    count(*) FILTER (WHERE c.in_c)::int,
    count(*) FILTER (WHERE c.in_p)::int
  FROM classified c
  GROUP BY c.karat
  ORDER BY 2, 1;
$$;

GRANT EXECUTE ON FUNCTION public.get_karat_metrics(date, date, date, date, text) TO anon, authenticated;
