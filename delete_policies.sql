-- Run this in the Supabase SQL editor ONLY if deleting from the Admin panel
-- reports "Delete was blocked by the database". With Row Level Security on,
-- Supabase silently ignores deletes that no policy allows.
-- Note: this lets anyone with the anon key delete these rows.

CREATE POLICY "Allow delete category_metrics" ON category_metrics
  FOR DELETE USING (true);

CREATE POLICY "Allow delete product_metrics" ON product_metrics
  FOR DELETE USING (true);

CREATE POLICY "Allow delete weekly_performance_metrics" ON weekly_performance_metrics
  FOR DELETE USING (true);
