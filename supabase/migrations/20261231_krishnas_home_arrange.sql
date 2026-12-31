-- Per-plant custom home layout.
--
-- plants.home_layout (jsonb) stores { pinned: [tab keys, ordered], hidden: [tab keys] }:
-- which modules are pinned to a top row on the home launcher and which are hidden
-- from it. Hidden tiles stay reachable from the ☰ menu / sidebar — this reshapes
-- the home dashboard only, never access.
--
-- The in-app "Arrange home" control (drag to reorder pinned, 📌 pin, 👁 hide) is
-- gated per plant via plants.extra_modules (module key 'home_arrange'), the same
-- opt-in mechanism as the Salary Calculator. Switched on for Krishnas Fittings
-- only; aborts if no Krishnas plant is found so it can never touch another company.
BEGIN;

ALTER TABLE public.plants ADD COLUMN IF NOT EXISTS home_layout jsonb;

DO $$
DECLARE n int;
BEGIN
  SELECT count(*) INTO n FROM public.plants WHERE name ~* '^\s*(sri\s+)?krishna''?s?\s+fittings?';
  IF n < 1 THEN RAISE EXCEPTION 'No Krishnas Fittings plant found'; END IF;
  UPDATE public.plants
     SET extra_modules = array_append(coalesce(extra_modules, '{}'), 'home_arrange')
   WHERE name ~* '^\s*(sri\s+)?krishna''?s?\s+fittings?'
     AND NOT ('home_arrange' = ANY(coalesce(extra_modules, '{}')));
END $$;

COMMIT;
NOTIFY pgrst, 'reload schema';
