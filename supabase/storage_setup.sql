-- =============================================================================
-- FinLedger – Standalone Supabase Storage Setup & Policies
-- (Already included inside migration.sql; provided separately for quick audit
--  or re-applying Storage rules independently.)
-- =============================================================================

BEGIN;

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

-- finledger-pdfs: authorized FinLedger users can read/upload/update/delete; zero anon access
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

-- finledger-brand-assets: authorized users can read; admins only can write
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

COMMIT;
