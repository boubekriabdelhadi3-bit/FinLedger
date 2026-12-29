/* ============================================================================
 * FinLedger Public Supabase Configuration (SAFE FOR BROWSERS / GITHUB PAGES)
 * ----------------------------------------------------------------------------
 * SETUP:
 *   1. Copy this file to `config.js` in the same folder as `index.html`.
 *   2. Replace the two placeholder values below with your NEW Supabase project:
 *      Supabase Dashboard -> Project Settings -> API
 *        - Project URL     -> https://YOUR-PROJECT-REF.supabase.co
 *        - Publishable Key -> sb_publishable_... (or legacy anon JWT eyJ...)
 *
 * SECURITY:
 *   - NEVER put `service_role` or `sb_secret_...` keys in this file or GitHub.
 *   - All database tables & Storage buckets are protected by strict RLS policies
 *     with ZERO anonymous access.
 * ============================================================================ */
window.FINLEDGER_SUPABASE_URL = 'https://YOUR-PROJECT-REF.supabase.co';
window.FINLEDGER_SUPABASE_ANON_KEY = 'PASTE_YOUR_SUPABASE_PUBLISHABLE_KEY_HERE';
