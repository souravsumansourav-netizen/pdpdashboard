-- 1. Gold biscuits are bullion like coins: classify them as Coin.
CREATE OR REPLACE FUNCTION public.classify_product_karat(p_name text, p_category text, p_title_karat text)
RETURNS text LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
  SELECT CASE
    WHEN p_title_karat IS NOT NULL THEN p_title_karat
    WHEN p_category ILIKE 'coin%'
      OR public.normalize_product_name(p_name) LIKE '%coin%'
      OR public.normalize_product_name(p_name) LIKE '%biscuit%' THEN 'Coin'
    WHEN public.normalize_product_name(p_name) LIKE '%gift card%' THEN 'Gift Card'
    WHEN substring(public.normalize_product_name(p_name) FROM '(?:^|[^0-9])(9|10|14|18|22|24)\s*(?:kt|k|karat|carat)\y') IS NOT NULL
      THEN substring(public.normalize_product_name(p_name) FROM '(?:^|[^0-9])(9|10|14|18|22|24)\s*(?:kt|k|karat|carat)\y') || 'KT'
    WHEN public.normalize_product_name(p_name) LIKE '%platinum%' THEN 'Platinum'
    WHEN public.normalize_product_name(p_name) LIKE '%silver%' THEN 'Silver'
    ELSE 'Unclassified'
  END
$$;

-- 2. Replace the materialized title lookup with a table kept current by a trigger
--    on sku_attribute_master (no slow full refresh needed after attribute uploads).
DROP FUNCTION IF EXISTS public.refresh_sku_title_karat();
DROP MATERIALIZED VIEW IF EXISTS public.sku_title_karat;

CREATE TABLE public.sku_title_karat (
  n     text PRIMARY KEY,
  karat text NOT NULL
);
ALTER TABLE public.sku_title_karat ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Read sku title karat" ON public.sku_title_karat FOR SELECT USING (true);
GRANT SELECT ON public.sku_title_karat TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.recompute_sku_title_karat(p_n text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_karat text;
BEGIN
  IF p_n IS NULL OR p_n = '' THEN RETURN; END IF;
  SELECT k INTO v_karat FROM (
    SELECT public.classify_sku_karat(base_sku) AS k, count(*) AS c
    FROM public.sku_attribute_master
    WHERE public.normalize_product_name(attributes->>'TITLE') = p_n
    GROUP BY 1
  ) t WHERE k IS NOT NULL ORDER BY c DESC, k LIMIT 1;

  IF v_karat IS NULL THEN
    DELETE FROM public.sku_title_karat WHERE n = p_n;
  ELSE
    INSERT INTO public.sku_title_karat (n, karat) VALUES (p_n, v_karat)
    ON CONFLICT (n) DO UPDATE SET karat = EXCLUDED.karat;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.trg_sku_master_title_karat()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    PERFORM public.recompute_sku_title_karat(public.normalize_product_name(OLD.attributes->>'TITLE'));
  END IF;
  IF TG_OP IN ('INSERT', 'UPDATE') THEN
    PERFORM public.recompute_sku_title_karat(public.normalize_product_name(NEW.attributes->>'TITLE'));
  END IF;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS sku_master_title_karat ON public.sku_attribute_master;
CREATE TRIGGER sku_master_title_karat
  AFTER INSERT OR UPDATE OR DELETE ON public.sku_attribute_master
  FOR EACH ROW EXECUTE FUNCTION public.trg_sku_master_title_karat();

INSERT INTO public.sku_title_karat (n, karat)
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

-- 3. Monthly summary refresh, optionally for a single platform (keeps each
--    API call short).
DROP FUNCTION IF EXISTS public.refresh_karat_month(date);
CREATE FUNCTION public.refresh_karat_month(p_date date, p_platform text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  DELETE FROM public.karat_monthly_metrics
  WHERE upload_date = p_date AND (p_platform IS NULL OR platform = p_platform);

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
  WHERE pm.upload_date = p_date AND (p_platform IS NULL OR pm.platform = p_platform)
  GROUP BY 1, 2, 3;
END;
$$;
GRANT EXECUTE ON FUNCTION public.refresh_karat_month(date, text) TO anon, authenticated;

-- Rebuild every month with the updated rules.
DO $$
DECLARE d date;
BEGIN
  FOR d IN SELECT DISTINCT upload_date FROM public.product_metrics ORDER BY 1 LOOP
    PERFORM public.refresh_karat_month(d);
  END LOOP;
END $$;
