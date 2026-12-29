-- =============================================================================
-- FinLedger – Consolidated Upgrade Migration (2026-12-29)
-- =============================================================================
-- Purpose:
--   1. Adds all 27th-table & multi-case/14-cell governance schema pieces:
--      - `public.sql_extract_presets` + strict RLS
--      - `case_index`, `line_index`, `follow_up_target` on `queries` & `requests`
--      - `cells jsonb` (all 14 Scenario Matrix keys) on `scenario_matrix_rules`
--        plus automatic backfill from the 8 legacy columns
--      - Non-destructive merge of any legacy `public.scenario_matrix` rows into
--        `public.scenario_matrix_rules` (resolves naming inconsistency cleanly)
--      - `public.resolve_login_profile_by_username` RPC (service_role only)
--      - Case-insensitive unique username index
--      - Exact 10-digit `allocate_ticket_number` RPC (YYMMDD0001)
--   2. Locks down `ticket_sequences` & `sql_extract_presets` with RLS.
--   3. Ensures both private Storage buckets (`finledger-pdfs`,
--      `finledger-brand-assets`) and matching RLS policies exist.
--   4. Enables PostgreSQL `supabase_realtime` publication across ALL shared
--      FinLedger tables so every connected authorized user receives live
--      INSERT / UPDATE / DELETE changes automatically without page refresh.
--   5. Reloads PostgREST schema cache (`NOTIFY pgrst, 'reload schema'`).
--
-- Safety: 100% idempotent, non-destructive (never drops tables or rows).
-- =============================================================================

BEGIN;

-- 1. Username-login uniqueness & restricted server-side RPC
CREATE UNIQUE INDEX IF NOT EXISTS idx_user_profiles_username_lower
  ON public.user_profiles (lower(btrim(username)));

UPDATE public.user_profiles
   SET username = btrim(username)
 WHERE username <> btrim(username);

INSERT INTO public.app_settings (id) VALUES (1) ON CONFLICT (id) DO NOTHING;
INSERT INTO public.detail_sql_config (id) VALUES (1) ON CONFLICT (id) DO NOTHING;

CREATE OR REPLACE FUNCTION public.resolve_login_profile_by_username(p_username text)
RETURNS TABLE (
  id uuid,
  username text,
  email text,
  active boolean
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT up.id, up.username, up.email, up.active
  FROM public.user_profiles up
  WHERE lower(btrim(up.username)) = lower(btrim(p_username))
  LIMIT 1;
$$;

REVOKE ALL ON FUNCTION public.resolve_login_profile_by_username(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.resolve_login_profile_by_username(text) FROM anon;
REVOKE ALL ON FUNCTION public.resolve_login_profile_by_username(text) FROM authenticated;
GRANT EXECUTE ON FUNCTION public.resolve_login_profile_by_username(text) TO service_role;

-- 2. Exact 10-digit Ticket Sequence Table & RPC (YYMMDD0001)
CREATE TABLE IF NOT EXISTS public.ticket_sequences (
  seq_key text PRIMARY KEY,
  last_value bigint NOT NULL DEFAULT 0,
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.ticket_sequences ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "No direct access to ticket_sequences" ON public.ticket_sequences;
CREATE POLICY "No direct access to ticket_sequences"
  ON public.ticket_sequences
  FOR ALL
  TO authenticated
  USING (false)
  WITH CHECK (false);

CREATE OR REPLACE FUNCTION public.allocate_ticket_number(p_kind text DEFAULT 'query')
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_day text := to_char(now() AT TIME ZONE 'UTC', 'YYMMDD');
  v_seq_key text := 'TICKET_' || v_day;
  v_next bigint;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.is_authorized_user() THEN
    RAISE EXCEPTION 'Authorized FinLedger account required to allocate ticket numbers.';
  END IF;

  INSERT INTO public.ticket_sequences (seq_key, last_value, updated_at)
  VALUES (v_seq_key, 1, now())
  ON CONFLICT (seq_key) DO UPDATE
    SET last_value = public.ticket_sequences.last_value + 1,
        updated_at = now()
  RETURNING last_value INTO v_next;

  RETURN v_day || lpad(v_next::text, 4, '0');
END;
$$;

REVOKE ALL ON FUNCTION public.allocate_ticket_number(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.allocate_ticket_number(text) FROM anon;
GRANT EXECUTE ON FUNCTION public.allocate_ticket_number(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.allocate_ticket_number(text) TO service_role;

-- 3. Multi-case / multi-line / follow-up columns & performance indexes
ALTER TABLE public.queries ADD COLUMN IF NOT EXISTS concern text NOT NULL DEFAULT '';
ALTER TABLE public.queries ADD COLUMN IF NOT EXISTS ref_az text NOT NULL DEFAULT '';
ALTER TABLE public.queries ADD COLUMN IF NOT EXISTS case_index integer NOT NULL DEFAULT 1;
ALTER TABLE public.queries ADD COLUMN IF NOT EXISTS line_index integer NOT NULL DEFAULT 1;
ALTER TABLE public.queries ADD COLUMN IF NOT EXISTS follow_up_target text NOT NULL DEFAULT '';
ALTER TABLE public.queries ALTER COLUMN team DROP NOT NULL;

ALTER TABLE public.requests ADD COLUMN IF NOT EXISTS concern text NOT NULL DEFAULT '';
ALTER TABLE public.requests ADD COLUMN IF NOT EXISTS ref_az text NOT NULL DEFAULT '';
ALTER TABLE public.requests ADD COLUMN IF NOT EXISTS case_index integer NOT NULL DEFAULT 1;
ALTER TABLE public.requests ADD COLUMN IF NOT EXISTS line_index integer NOT NULL DEFAULT 1;
ALTER TABLE public.requests ADD COLUMN IF NOT EXISTS follow_up_target text NOT NULL DEFAULT '';
ALTER TABLE public.requests ALTER COLUMN team DROP NOT NULL;

CREATE INDEX IF NOT EXISTS idx_queries_id_query ON public.queries (id_query);
CREATE INDEX IF NOT EXISTS idx_requests_id_request ON public.requests (id_request);
CREATE INDEX IF NOT EXISTS idx_queries_concern ON public.queries (concern);
CREATE INDEX IF NOT EXISTS idx_queries_ref_az ON public.queries (ref_az);
CREATE INDEX IF NOT EXISTS idx_drafts_supplier_inv ON public.drafts (lower(supplier), lower(invoice_credit_no));
CREATE INDEX IF NOT EXISTS idx_queries_supplier_inv ON public.queries (lower(supplier), lower(n_invoice));
CREATE INDEX IF NOT EXISTS idx_requests_supplier_inv ON public.requests (lower(supplier), lower(n_invoice));

-- 4. DetailSQL Saved Extract Presets (27th table) + RLS
CREATE TABLE IF NOT EXISTS public.sql_extract_presets (
  id text PRIMARY KEY,
  name text NOT NULL,
  table_name text NOT NULL,
  schema_name text NOT NULL DEFAULT 'dbo',
  columns jsonb NOT NULL DEFAULT '[]'::jsonb,
  where_clause text NOT NULL DEFAULT '',
  row_limit integer NOT NULL DEFAULT 500,
  created_by text NOT NULL DEFAULT '',
  created_by_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

DROP TRIGGER IF EXISTS trg_sql_extract_presets_updated_at ON public.sql_extract_presets;
CREATE TRIGGER trg_sql_extract_presets_updated_at
  BEFORE UPDATE ON public.sql_extract_presets
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.sql_extract_presets ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Authorized users can read sql_extract_presets" ON public.sql_extract_presets;
CREATE POLICY "Authorized users can read sql_extract_presets"
  ON public.sql_extract_presets FOR SELECT
  TO authenticated
  USING (public.is_authorized_user());

DROP POLICY IF EXISTS "Admins can insert sql_extract_presets" ON public.sql_extract_presets;
CREATE POLICY "Admins can insert sql_extract_presets"
  ON public.sql_extract_presets FOR INSERT
  TO authenticated
  WITH CHECK (public.is_admin_user());

DROP POLICY IF EXISTS "Admins can update sql_extract_presets" ON public.sql_extract_presets;
CREATE POLICY "Admins can update sql_extract_presets"
  ON public.sql_extract_presets FOR UPDATE
  TO authenticated
  USING (public.is_admin_user())
  WITH CHECK (public.is_admin_user());

DROP POLICY IF EXISTS "Admins can delete sql_extract_presets" ON public.sql_extract_presets;
CREATE POLICY "Admins can delete sql_extract_presets"
  ON public.sql_extract_presets FOR DELETE
  TO authenticated
  USING (public.is_admin_user());

-- 5. Unify Scenario Matrix (`scenario_matrix_rules` is canonical; supports all 14 cell keys)
ALTER TABLE public.scenario_matrix_rules ADD COLUMN IF NOT EXISTS concern text NOT NULL DEFAULT '';
ALTER TABLE public.scenario_matrix_rules ADD COLUMN IF NOT EXISTS visible_to text NOT NULL DEFAULT 'All Users';
ALTER TABLE public.scenario_matrix_rules ADD COLUMN IF NOT EXISTS cells jsonb NOT NULL DEFAULT '{}'::jsonb;
ALTER TABLE public.scenario_matrix_rules ADD COLUMN IF NOT EXISTS field_metadata jsonb NOT NULL DEFAULT '{}'::jsonb;

ALTER TABLE public.scenario_matrix_rules DROP CONSTRAINT IF EXISTS scenario_matrix_rules_applies_to_check;
ALTER TABLE public.scenario_matrix_rules ADD CONSTRAINT scenario_matrix_rules_applies_to_check
  CHECK (applies_to IN ('Query', 'Request', 'Both', 'Draft'));

-- Drop strict UNIQUE (type_query, applies_to) if it blocks multiple concerns sharing a query label
ALTER TABLE public.scenario_matrix_rules DROP CONSTRAINT IF EXISTS scenario_matrix_rules_type_query_applies_to_key;
CREATE INDEX IF NOT EXISTS idx_scenario_matrix_rules_concern ON public.scenario_matrix_rules (concern);
CREATE INDEX IF NOT EXISTS idx_scenario_matrix_rules_scope ON public.scenario_matrix_rules (applies_to);

-- Backfill `cells` JSONB with all 14 canonical keys from the 8 legacy columns (preserving existing JSON keys)
UPDATE public.scenario_matrix_rules
SET cells = jsonb_build_object(
  'company', COALESCE(NULLIF(cells->>'company', ''), 'required'),
  'supplier', COALESCE(NULLIF(cells->>'supplier', ''), 'required'),
  'responsable', COALESCE(NULLIF(cells->>'responsable', ''), 'required'),
  'followUpTarget', COALESCE(NULLIF(cells->>'followUpTarget', ''), 'optional'),
  'nInvoice', COALESCE(NULLIF(cells->>'nInvoice', ''), n_invoice, 'required'),
  'dateInvoice', COALESCE(NULLIF(cells->>'dateInvoice', ''), date_invoice, 'required'),
  'amount', COALESCE(NULLIF(cells->>'amount', ''), amount, 'required'),
  'browseLinkPdf', COALESCE(NULLIF(cells->>'browseLinkPdf', ''), browse_link_pdf, 'optional'),
  'jobNumber', COALESCE(NULLIF(cells->>'jobNumber', ''), job_number, 'optional'),
  'typeCharge', COALESCE(NULLIF(cells->>'typeCharge', ''), type_charge, 'optional'),
  'lineAmount', COALESCE(NULLIF(cells->>'lineAmount', ''), 'optional'),
  'differenceAmount', COALESCE(NULLIF(cells->>'differenceAmount', ''), difference_amount, 'optional'),
  'comment', COALESCE(NULLIF(cells->>'comment', ''), comment, 'required'),
  'refAZ', COALESCE(NULLIF(cells->>'refAZ', ''), 'optional')
)
WHERE cells IS NULL
   OR cells = '{}'::jsonb
   OR NOT (cells ?& ARRAY[
     'company','supplier','responsable','followUpTarget','nInvoice','dateInvoice',
     'amount','browseLinkPdf','jobNumber','typeCharge','lineAmount',
     'differenceAmount','comment','refAZ'
   ]);

-- Non-destructively copy any legacy rows from `public.scenario_matrix` (created by 20261227) into `scenario_matrix_rules`
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.tables
    WHERE table_schema = 'public' AND table_name = 'scenario_matrix'
  ) THEN
    INSERT INTO public.scenario_matrix_rules (
      id, concern, type_query, applies_to, visible_to,
      browse_link_pdf, n_invoice, date_invoice, amount,
      job_number, type_charge, difference_amount, comment,
      cells, field_metadata
    )
    SELECT
      sm.id,
      COALESCE(sm.concern, ''),
      COALESCE(sm.type_query, 'Custom Scenario'),
      CASE WHEN sm.applies_to IN ('Query','Request','Both','Draft') THEN sm.applies_to ELSE 'Both' END,
      COALESCE(sm.visible_to, 'All Users'),
      CASE WHEN sm.cells->>'browseLinkPdf' IN ('required','optional','hidden') THEN sm.cells->>'browseLinkPdf' ELSE 'optional' END,
      CASE WHEN sm.cells->>'nInvoice' IN ('required','optional','hidden') THEN sm.cells->>'nInvoice' ELSE 'required' END,
      CASE WHEN sm.cells->>'dateInvoice' IN ('required','optional','hidden') THEN sm.cells->>'dateInvoice' ELSE 'required' END,
      CASE WHEN sm.cells->>'amount' IN ('required','optional','hidden') THEN sm.cells->>'amount' ELSE 'required' END,
      CASE WHEN sm.cells->>'jobNumber' IN ('required','optional','hidden') THEN sm.cells->>'jobNumber' ELSE 'optional' END,
      CASE WHEN sm.cells->>'typeCharge' IN ('required','optional','hidden') THEN sm.cells->>'typeCharge' ELSE 'optional' END,
      CASE WHEN sm.cells->>'differenceAmount' IN ('required','optional','hidden') THEN sm.cells->>'differenceAmount' ELSE 'optional' END,
      CASE WHEN sm.cells->>'comment' IN ('required','optional','hidden') THEN sm.cells->>'comment' ELSE 'required' END,
      jsonb_build_object(
        'company', COALESCE(NULLIF(sm.cells->>'company',''), 'required'),
        'supplier', COALESCE(NULLIF(sm.cells->>'supplier',''), 'required'),
        'responsable', COALESCE(NULLIF(sm.cells->>'responsable',''), 'required'),
        'followUpTarget', COALESCE(NULLIF(sm.cells->>'followUpTarget',''), 'optional'),
        'nInvoice', COALESCE(NULLIF(sm.cells->>'nInvoice',''), 'required'),
        'dateInvoice', COALESCE(NULLIF(sm.cells->>'dateInvoice',''), 'required'),
        'amount', COALESCE(NULLIF(sm.cells->>'amount',''), 'required'),
        'browseLinkPdf', COALESCE(NULLIF(sm.cells->>'browseLinkPdf',''), 'optional'),
        'jobNumber', COALESCE(NULLIF(sm.cells->>'jobNumber',''), 'optional'),
        'typeCharge', COALESCE(NULLIF(sm.cells->>'typeCharge',''), 'optional'),
        'lineAmount', COALESCE(NULLIF(sm.cells->>'lineAmount',''), 'optional'),
        'differenceAmount', COALESCE(NULLIF(sm.cells->>'differenceAmount',''), 'optional'),
        'comment', COALESCE(NULLIF(sm.cells->>'comment',''), 'required'),
        'refAZ', COALESCE(NULLIF(sm.cells->>'refAZ',''), 'optional')
      ),
      COALESCE(sm.field_metadata, '{}'::jsonb)
    FROM public.scenario_matrix sm
    ON CONFLICT (id) DO NOTHING;

    -- Keep RLS locked on legacy table so no anon access ever exists
    ALTER TABLE public.scenario_matrix ENABLE ROW LEVEL SECURITY;
    DROP POLICY IF EXISTS "Authorized users can read legacy scenario_matrix" ON public.scenario_matrix;
    CREATE POLICY "Authorized users can read legacy scenario_matrix"
      ON public.scenario_matrix FOR SELECT
      TO authenticated
      USING (public.is_authorized_user());
  END IF;
END $$;

-- 6. Statuses & Field Schemas 9 data types alignment
ALTER TABLE public.statuses ADD COLUMN IF NOT EXISTS require_comment boolean NOT NULL DEFAULT true;
ALTER TABLE public.statuses ADD COLUMN IF NOT EXISTS min_comment_chars integer NOT NULL DEFAULT 25;
ALTER TABLE public.statuses ADD COLUMN IF NOT EXISTS require_ref_az boolean NOT NULL DEFAULT false;
ALTER TABLE public.statuses ADD COLUMN IF NOT EXISTS exigible_fields jsonb NOT NULL DEFAULT '[]'::jsonb;

ALTER TABLE public.field_schemas DROP CONSTRAINT IF EXISTS field_schemas_data_type_check;
ALTER TABLE public.field_schemas ADD CONSTRAINT field_schemas_data_type_check
  CHECK (data_type IN ('Text', 'Long Text', 'Chart / Lookup', 'Dropdown List', 'Email List', 'Date', 'Number / Amount', 'PDF / File', 'Boolean / Flag'));

-- 7. Shared Basket persistence completeness
ALTER TABLE public.basket_files ADD COLUMN IF NOT EXISTS storage_bucket text NOT NULL DEFAULT 'finledger-pdfs';
ALTER TABLE public.basket_files ADD COLUMN IF NOT EXISTS storage_path text NOT NULL DEFAULT '';
ALTER TABLE public.basket_files ADD COLUMN IF NOT EXISTS pdf_id text NULL;
ALTER TABLE public.basket_files ADD COLUMN IF NOT EXISTS company text NOT NULL DEFAULT '';
ALTER TABLE public.basket_files ADD COLUMN IF NOT EXISTS supplier text NOT NULL DEFAULT '';
ALTER TABLE public.basket_files ADD COLUMN IF NOT EXISTS identified_at text NOT NULL DEFAULT '';
ALTER TABLE public.basket_files ADD COLUMN IF NOT EXISTS identified_by text NOT NULL DEFAULT '';
ALTER TABLE public.basket_files ADD COLUMN IF NOT EXISTS file_data_base64 text NULL;
ALTER TABLE public.basket_files ADD COLUMN IF NOT EXISTS assigned_kind text NULL;
ALTER TABLE public.basket_files ADD COLUMN IF NOT EXISTS assigned_ref text NULL;
ALTER TABLE public.basket_files ADD COLUMN IF NOT EXISTS uploaded_by text NOT NULL DEFAULT '';
ALTER TABLE public.basket_files ADD COLUMN IF NOT EXISTS uploaded_by_user_id uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL;
ALTER TABLE public.basket_files ADD COLUMN IF NOT EXISTS uploaded_at text NOT NULL DEFAULT '';

-- 8. Ensure Supabase Storage buckets & policies match RBAC
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'finledger-pdfs',
  'finledger-pdfs',
  false,
  20971520,
  ARRAY[
    'application/pdf',
    'application/vnd.ms-excel',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'text/csv',
    'application/csv',
    'text/plain',
    'image/png',
    'image/jpeg',
    'image/webp',
    'application/msword',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'application/octet-stream'
  ]
)
ON CONFLICT (id) DO UPDATE
SET public = false,
    file_size_limit = GREATEST(COALESCE(storage.buckets.file_size_limit, 0), EXCLUDED.file_size_limit),
    allowed_mime_types = EXCLUDED.allowed_mime_types;

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'finledger-brand-assets',
  'finledger-brand-assets',
  false,
  5242880,
  ARRAY['image/png', 'image/jpeg', 'image/webp', 'image/svg+xml']
)
ON CONFLICT (id) DO UPDATE
SET public = false,
    file_size_limit = GREATEST(COALESCE(storage.buckets.file_size_limit, 0), EXCLUDED.file_size_limit),
    allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS "Authorized users can read finledger-pdfs" ON storage.objects;
CREATE POLICY "Authorized users can read finledger-pdfs"
  ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'finledger-pdfs' AND public.is_authorized_user());

DROP POLICY IF EXISTS "Authorized users can upload finledger-pdfs" ON storage.objects;
CREATE POLICY "Authorized users can upload finledger-pdfs"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'finledger-pdfs' AND public.is_authorized_user());

DROP POLICY IF EXISTS "Authorized users can update finledger-pdfs" ON storage.objects;
CREATE POLICY "Authorized users can update finledger-pdfs"
  ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'finledger-pdfs' AND public.is_authorized_user())
  WITH CHECK (bucket_id = 'finledger-pdfs' AND public.is_authorized_user());

DROP POLICY IF EXISTS "Authorized users can delete finledger-pdfs" ON storage.objects;
CREATE POLICY "Authorized users can delete finledger-pdfs"
  ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'finledger-pdfs' AND public.is_authorized_user());

DROP POLICY IF EXISTS "Authorized users can read finledger-brand-assets" ON storage.objects;
CREATE POLICY "Authorized users can read finledger-brand-assets"
  ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'finledger-brand-assets' AND public.is_authorized_user());

DROP POLICY IF EXISTS "Admins can upload finledger-brand-assets" ON storage.objects;
CREATE POLICY "Admins can upload finledger-brand-assets"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'finledger-brand-assets' AND public.is_admin_user());

DROP POLICY IF EXISTS "Admins can update finledger-brand-assets" ON storage.objects;
CREATE POLICY "Admins can update finledger-brand-assets"
  ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'finledger-brand-assets' AND public.is_admin_user())
  WITH CHECK (bucket_id = 'finledger-brand-assets' AND public.is_admin_user());

DROP POLICY IF EXISTS "Admins can delete finledger-brand-assets" ON storage.objects;
CREATE POLICY "Admins can delete finledger-brand-assets"
  ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'finledger-brand-assets' AND public.is_admin_user());

-- 9. FULL SUPABASE REALTIME PUBLICATION across ALL shared FinLedger tables (26 tables)
--    (`ticket_sequences` is intentionally excluded because it is internal/RPC-only.)
DO $$
DECLARE
  v_table text;
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
    FOREACH v_table IN ARRAY ARRAY[
      'user_profiles',
      'app_settings',
      'detail_sql_config',
      'companies',
      'teams',
      'suppliers',
      'responsible',
      'charge_types',
      'query_types',
      'statuses',
      'pdf_documents',
      'basket_files',
      'drafts',
      'queries',
      'requests',
      'ticket_status_history',
      'unposted_transactions',
      'identification_ie',
      'identification_uk',
      'identification_efs',
      'edi_transactions',
      'decisions',
      'scenario_matrix_rules',
      'field_schemas',
      'dataset_snapshots',
      'sql_extract_presets'
    ] LOOP
      IF EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = 'public' AND table_name = v_table
      ) THEN
        BEGIN
          EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I;', v_table);
        EXCEPTION WHEN duplicate_object THEN
          NULL;
        END;
      END IF;
    END LOOP;
  END IF;
END $$;

COMMIT;

NOTIFY pgrst, 'reload schema';
