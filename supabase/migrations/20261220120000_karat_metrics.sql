-- Karat module for the Weekly Trends dashboard.
-- Knowledge source: "Jew_Product Code Logic" (Tanishq product code structure).
--   Digits 1-2 of a product code (base SKU) = karatage / product type
--   Digit 7 = product category (Z = coins)

-- 1. Karatage / product type codes (digits 1 & 2)
CREATE TABLE IF NOT EXISTS public.jewellery_karat_codes (
  code        text PRIMARY KEY,
  description text NOT NULL,
  karat_group text NOT NULL,   -- label shown on the dashboard
  is_coin     boolean NOT NULL DEFAULT false,
  sort_order  int NOT NULL
);

INSERT INTO public.jewellery_karat_codes (code, description, karat_group, is_coin, sort_order) VALUES
  ('50', '18KT - Finished Jewellery',               '18KT',     false, 1),
  ('51', '22KT - Finished Jewellery',               '22KT',     false, 2),
  ('52', '24KT - Finished Jewellery',               '24KT',     false, 6),
  ('53', '9KT - Finished Jewellery',                '9KT',      false, 3),
  ('54', '10KT - Finished Jewellery',               '10KT',     false, 5),
  ('55', '14KT - Finished Jewellery',               '14KT',     false, 4),
  ('74', 'Platinum (950 Purity) - Finished Jewellery', 'Platinum', false, 7),
  ('A1', 'Silver (92.5) - Finished Jewellery',      'Silver',   false, 8),
  ('A2', 'Silver (100) - Finished Jewellery',       'Silver',   false, 8),
  ('A3', 'Silver (50:50) - Finished Jewellery',     'Silver',   false, 8),
  ('A5', 'Silver Ware (92.5) - Finished Jewellery', 'Silver',   false, 8),
  ('60', 'Gold Coins',                              'Coin',     true,  90),
  ('70', 'Platinum Coins',                          'Coin',     true,  90),
  ('80', 'Silver Coins',                            'Coin',     true,  90)
ON CONFLICT (code) DO UPDATE SET
  description = EXCLUDED.description,
  karat_group = EXCLUDED.karat_group,
  is_coin     = EXCLUDED.is_coin,
  sort_order  = EXCLUDED.sort_order;

-- 2. Product category codes (digit 7)
CREATE TABLE IF NOT EXISTS public.jewellery_category_codes (
  code        text PRIMARY KEY,
  description text NOT NULL
);

INSERT INTO public.jewellery_category_codes (code, description) VALUES
  ('B', 'Bracelets'), ('C', 'Chains'), ('D', 'Drop Earring'), ('F', 'Finger Ring / Wide Ring'),
  ('H', 'Hoop Earring'), ('K', 'Tikka'), ('N', 'Neckwear / Collar / Choker'), ('O', 'Nose Pin'),
  ('P', 'Pendant / Mangal Sutra Pendants'), ('S', 'Stud Earring'), ('U', 'Spectacle'), ('V', 'Bangle'),
  ('X', 'Others (Ear Jacket, Anklet, Pendant Jackets, Cuff Link, Collet/Idol, Charms, Brooch, Mattal, Tie Pin, Armlet, Kurta Button)'),
  ('Y', 'Mangal Sutra'), ('Z', 'Coins'),
  ('1', 'Pendant + Earring'), ('2', 'Neckwear + Earring'), ('3', 'Neckwear + Earring + Tikka'),
  ('4', 'Neckwear + Earring + Tikka + Bangle'), ('6', 'Neckwear + Earring + Fingerring'),
  ('8', 'Neckwear + Earring + Tikka + Fingerring')
ON CONFLICT (code) DO UPDATE SET description = EXCLUDED.description;

ALTER TABLE public.jewellery_karat_codes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.jewellery_category_codes ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Read karat codes" ON public.jewellery_karat_codes;
CREATE POLICY "Read karat codes" ON public.jewellery_karat_codes FOR SELECT USING (true);
DROP POLICY IF EXISTS "Read category codes" ON public.jewellery_category_codes;
CREATE POLICY "Read category codes" ON public.jewellery_category_codes FOR SELECT USING (true);

-- 3. Helpers
CREATE OR REPLACE FUNCTION public.normalize_product_name(t text)
RETURNS text LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT lower(regexp_replace(btrim(coalesce(t, '')), '\s+', ' ', 'g'))
$$;

-- Karat group for a base SKU using the product code logic.
CREATE OR REPLACE FUNCTION public.classify_sku_karat(sku text)
RETURNS text LANGUAGE sql STABLE PARALLEL SAFE AS $$
  SELECT CASE
    WHEN sku IS NULL OR length(btrim(sku)) < 2 THEN NULL
    WHEN upper(substr(btrim(sku), 7, 1)) = 'Z' THEN 'Coin'
    ELSE (SELECT k.karat_group FROM public.jewellery_karat_codes k
          WHERE k.code = upper(substr(btrim(sku), 1, 2)))
  END
$$;

CREATE INDEX IF NOT EXISTS idx_sku_master_title_norm
  ON public.sku_attribute_master (public.normalize_product_name(attributes->>'TITLE'));

-- 4. Karat-wise Add to Cart and Find in Store for two periods.
-- Product names in product_metrics are matched to sku_attribute_master by TITLE to get
-- the base SKU (and so the karat code). If no SKU matches, the karat is read from the
-- product name ("14KT", "18 Karat", ...), then platinum/silver keywords.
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
SET statement_timeout = '30s'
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
  title_karat AS (
    -- most common karat among SKUs sharing this title
    SELECT DISTINCT ON (nm.product_identifier) nm.product_identifier, g.k
    FROM names nm
    JOIN LATERAL (
      SELECT public.classify_sku_karat(m.base_sku) AS k, count(*) AS c
      FROM public.sku_attribute_master m
      WHERE public.normalize_product_name(m.attributes->>'TITLE') = nm.n
      GROUP BY 1
    ) g ON g.k IS NOT NULL
    ORDER BY nm.product_identifier, g.c DESC, g.k
  ),
  classified AS (
    SELECT
      nm.*,
      CASE
        WHEN tk.k IS NOT NULL THEN tk.k
        WHEN nm.category ILIKE 'coin%' OR nm.n LIKE '%coin%' THEN 'Coin'
        WHEN nm.n LIKE '%gift card%' THEN 'Gift Card'
        WHEN substring(nm.n FROM '(?:^|[^0-9])(9|10|14|18|22|24)\s*(?:kt|k|karat|carat)\y') IS NOT NULL
          THEN substring(nm.n FROM '(?:^|[^0-9])(9|10|14|18|22|24)\s*(?:kt|k|karat|carat)\y') || 'KT'
        WHEN nm.n LIKE '%platinum%' THEN 'Platinum'
        WHEN nm.n LIKE '%silver%' THEN 'Silver'
        ELSE 'Unclassified'
      END AS karat
    FROM names nm
    LEFT JOIN title_karat tk ON tk.product_identifier = nm.product_identifier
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
GRANT EXECUTE ON FUNCTION public.classify_sku_karat(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.normalize_product_name(text) TO anon, authenticated;
GRANT SELECT ON public.jewellery_karat_codes, public.jewellery_category_codes TO anon, authenticated;
