-- Salary Calculator (HR types monthly totals → salary + payslip).
-- Switched on for Krishnas Fittings ONLY, via plants.extra_modules.
--
-- Salary data is confidential, so unlike most plant tables it is NOT readable by
-- everyone in the plant: only plant_head / admin, or a role explicitly granted the
-- 'salary_calculator' module in People → Roles. A plant without the module gets
-- nothing, whatever the client does.
BEGIN;

CREATE OR REPLACE FUNCTION public.can_use_salary_calculator(p_plant_id uuid, p_write boolean DEFAULT false)
RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE v jsonb;
BEGIN
  IF auth.uid() IS NULL OR p_plant_id IS DISTINCT FROM public.my_plant_id() THEN RETURN false; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.plants p
                 WHERE p.id = p_plant_id AND 'salary_calculator' = ANY(p.extra_modules)) THEN RETURN false; END IF;
  IF EXISTS (SELECT 1 FROM public.users u
             WHERE u.id = auth.uid() AND u.role::text IN ('plant_head', 'admin')) THEN RETURN true; END IF;
  v := to_jsonb(public.my_permissions());
  RETURN EXISTS (
    SELECT 1 FROM jsonb_array_elements(coalesce(v->'permissions', '[]'::jsonb)) x
    WHERE x->>'module_key' = 'salary_calculator'
      AND (x->>'action' IN ('*', 'edit') OR (NOT p_write AND x->>'action' = 'view')));
END;
$function$;
REVOKE ALL ON FUNCTION public.can_use_salary_calculator(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_use_salary_calculator(uuid, boolean) TO authenticated;

CREATE TABLE IF NOT EXISTS public.mcp_salary_settings (
  plant_id              uuid PRIMARY KEY REFERENCES public.plants(id) ON DELETE CASCADE,
  day_basis             int          NOT NULL DEFAULT 26 CHECK (day_basis IN (0, 26, 30)),  -- 0 = calendar days
  shift_hours           numeric(4,2) NOT NULL DEFAULT 8   CHECK (shift_hours > 0 AND shift_hours <= 24),
  ot_multiplier         numeric(4,2) NOT NULL DEFAULT 1.5 CHECK (ot_multiplier >= 0),
  free_permission_hours numeric(5,2) NOT NULL DEFAULT 0   CHECK (free_permission_hours >= 0),
  updated_at            timestamptz  NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.mcp_salary_sheets (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  plant_id         uuid NOT NULL REFERENCES public.plants(id) ON DELETE CASCADE,
  user_id          uuid NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  month            date NOT NULL CHECK (extract(day FROM month) = 1),
  monthly_salary   numeric(12,2) NOT NULL DEFAULT 0 CHECK (monthly_salary >= 0),
  shift_hours      numeric(4,2)  CHECK (shift_hours > 0 AND shift_hours <= 24),  -- NULL = plant setting
  present_days     numeric(4,1)  NOT NULL DEFAULT 0 CHECK (present_days >= 0),
  absent_days      numeric(4,1)  NOT NULL DEFAULT 0 CHECK (absent_days >= 0),
  leave_days       numeric(4,1)  NOT NULL DEFAULT 0 CHECK (leave_days >= 0),
  ot_hours         numeric(6,2)  NOT NULL DEFAULT 0 CHECK (ot_hours >= 0),
  permission_hours numeric(6,2)  NOT NULL DEFAULT 0 CHECK (permission_hours >= 0),
  allowance        numeric(12,2) NOT NULL DEFAULT 0 CHECK (allowance >= 0),
  pf               numeric(12,2) NOT NULL DEFAULT 0 CHECK (pf >= 0),
  esi              numeric(12,2) NOT NULL DEFAULT 0 CHECK (esi >= 0),
  advance          numeric(12,2) NOT NULL DEFAULT 0 CHECK (advance >= 0),
  other_deduction  numeric(12,2) NOT NULL DEFAULT 0 CHECK (other_deduction >= 0),
  rules            jsonb,         -- settings frozen when the payslip was issued
  finalized_at     timestamptz,   -- set = payslip issued, row locked in the app
  updated_by       uuid DEFAULT auth.uid(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  UNIQUE (plant_id, user_id, month)
);
CREATE INDEX IF NOT EXISTS mcp_salary_sheets_month_idx ON public.mcp_salary_sheets (plant_id, month);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['mcp_salary_settings', 'mcp_salary_sheets'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM anon', t);
    EXECUTE format('GRANT SELECT, INSERT, UPDATE ON public.%I TO authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS salary_read ON public.%I', t);
    EXECUTE format('DROP POLICY IF EXISTS salary_insert ON public.%I', t);
    EXECUTE format('DROP POLICY IF EXISTS salary_update ON public.%I', t);
    EXECUTE format('CREATE POLICY salary_read ON public.%I FOR SELECT TO authenticated USING (public.can_use_salary_calculator(plant_id))', t);
    EXECUTE format('CREATE POLICY salary_insert ON public.%I FOR INSERT TO authenticated WITH CHECK (public.can_use_salary_calculator(plant_id, true))', t);
    EXECUTE format('CREATE POLICY salary_update ON public.%I FOR UPDATE TO authenticated USING (public.can_use_salary_calculator(plant_id, true)) WITH CHECK (public.can_use_salary_calculator(plant_id, true))', t);
  END LOOP;
END $$;

-- Switch the module on for Krishnas Fittings. Aborts everything unless exactly
-- one plant matches, so it can never land on another company by accident.
DO $$
DECLARE n int;
BEGIN
  SELECT count(*) INTO n FROM public.plants WHERE name ~* '^\s*(sri\s+)?krishna''?s?\s+fittings?';
  IF n <> 1 THEN RAISE EXCEPTION 'Expected exactly 1 Krishnas Fittings plant, found %', n; END IF;
  UPDATE public.plants
     SET extra_modules = array_append(coalesce(extra_modules, '{}'), 'salary_calculator')
   WHERE name ~* '^\s*(sri\s+)?krishna''?s?\s+fittings?'
     AND NOT ('salary_calculator' = ANY(coalesce(extra_modules, '{}')));
END $$;

COMMIT;
NOTIFY pgrst, 'reload schema';
