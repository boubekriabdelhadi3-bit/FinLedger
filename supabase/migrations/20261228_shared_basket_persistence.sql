-- =============================================================================
-- FinLedger – Supabase Migration: Shared Multi-User Document Basket Persistence
-- =============================================================================
-- Fixes basket files (PDF, Excel, CSV, Word, Images) disappearing when
-- connecting from another user or device.
-- Safe, idempotent migration to run in Supabase SQL Editor on ANY existing DB.
-- =============================================================================

BEGIN;

-- 1. Ensure `public.basket_files` exists with ALL columns including
--    Company/Supplier hierarchy and DB base64 fallback (`file_data_base64`).
CREATE TABLE IF NOT EXISTS public.basket_files (
  id text PRIMARY KEY,
  file_name text NOT NULL,
  mime_type text NOT NULL DEFAULT 'application/octet-stream',
  byte_size bigint NOT NULL DEFAULT 0,
  file_kind text NOT NULL DEFAULT 'other',
  storage_bucket text NOT NULL DEFAULT 'finledger-pdfs',
  storage_path text NOT NULL DEFAULT '',
  pdf_id text NULL,
  company text NOT NULL DEFAULT '',
  supplier text NOT NULL DEFAULT '',
  identified_at text NOT NULL DEFAULT '',
  identified_by text NOT NULL DEFAULT '',
  file_data_base64 text NULL,
  status text NOT NULL DEFAULT 'pending',
  assigned_kind text NULL,
  assigned_ref text NULL,
  uploaded_by text NOT NULL DEFAULT '',
  uploaded_by_user_id uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  uploaded_at text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now()
);

-- Add any missing columns on databases created by earlier migrations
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
ALTER TABLE public.basket_files ADD COLUMN IF NOT EXISTS created_at timestamptz NOT NULL DEFAULT now();

CREATE INDEX IF NOT EXISTS idx_basket_files_status_created
  ON public.basket_files (status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_basket_company_supplier
  ON public.basket_files (company, supplier, status);

-- 2. Enable RLS & grant full shared visibility to ALL active FinLedger users
ALTER TABLE public.basket_files ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS basket_files_select_authorized ON public.basket_files;
CREATE POLICY basket_files_select_authorized
  ON public.basket_files
  FOR SELECT
  TO authenticated
  USING (public.is_authorized_user());

DROP POLICY IF EXISTS basket_files_insert_authorized ON public.basket_files;
CREATE POLICY basket_files_insert_authorized
  ON public.basket_files
  FOR INSERT
  TO authenticated
  WITH CHECK (public.is_authorized_user());

DROP POLICY IF EXISTS basket_files_update_authorized ON public.basket_files;
CREATE POLICY basket_files_update_authorized
  ON public.basket_files
  FOR UPDATE
  TO authenticated
  USING (public.is_authorized_user())
  WITH CHECK (public.is_authorized_user());

DROP POLICY IF EXISTS basket_files_delete_admin_or_owner ON public.basket_files;
DROP POLICY IF EXISTS basket_files_delete_authorized ON public.basket_files;
CREATE POLICY basket_files_delete_authorized
  ON public.basket_files
  FOR DELETE
  TO authenticated
  USING (public.is_authorized_user());

GRANT SELECT, INSERT, UPDATE, DELETE ON public.basket_files TO authenticated;

-- 3. Ensure `finledger-pdfs` bucket exists and allows PDF, Excel, CSV, Word, Images & TXT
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

-- Ensure ALL authorized users can read/upload/update/delete inside `finledger-pdfs`
DROP POLICY IF EXISTS "Authorized users can read finledger-pdfs" ON storage.objects;
CREATE POLICY "Authorized users can read finledger-pdfs"
  ON storage.objects FOR SELECT
  TO authenticated
  USING (bucket_id = 'finledger-pdfs' AND public.is_authorized_user());

DROP POLICY IF EXISTS "Authorized users can upload finledger-pdfs" ON storage.objects;
CREATE POLICY "Authorized users can upload finledger-pdfs"
  ON storage.objects FOR INSERT
  TO authenticated
  WITH CHECK (bucket_id = 'finledger-pdfs' AND public.is_authorized_user());

DROP POLICY IF EXISTS "Authorized users can update finledger-pdfs" ON storage.objects;
CREATE POLICY "Authorized users can update finledger-pdfs"
  ON storage.objects FOR UPDATE
  TO authenticated
  USING (bucket_id = 'finledger-pdfs' AND public.is_authorized_user())
  WITH CHECK (bucket_id = 'finledger-pdfs' AND public.is_authorized_user());

DROP POLICY IF EXISTS "Authorized users can delete finledger-pdfs" ON storage.objects;
CREATE POLICY "Authorized users can delete finledger-pdfs"
  ON storage.objects FOR DELETE
  TO authenticated
  USING (bucket_id = 'finledger-pdfs' AND public.is_authorized_user());

-- 4. Enable Supabase Realtime on `public.basket_files` so every connected user
--    receives uploads, assignments, and deletions immediately.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
    BEGIN
      ALTER PUBLICATION supabase_realtime ADD TABLE public.basket_files;
    EXCEPTION WHEN duplicate_object THEN
      NULL;
    END;
  END IF;
END $$;

COMMIT;

-- Reload PostgREST schema cache immediately
NOTIFY pgrst, 'reload schema';
