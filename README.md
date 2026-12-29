# FinLedger Query & Invoice Suite — New Supabase + GitHub Pages Deployment

Complete, ready-to-deploy standalone web portal with:
- All **32 screens** preserved identically (UI, colors, fonts, layouts, modals, formulas, reports, Excel `ss:HRef` exports, Outlook Contact modal, Publish Shared HTML).
- **27 PostgreSQL tables** (including unified `scenario_matrix_rules` with all **14 cell rules** and `sql_extract_presets`).
- **Full multi-user Supabase Realtime synchronization** across **all 25 active app tables** (26 tables in DB publication) with debouncing, single-flight refresh locking, event deduplication, focus/online catch-up, and logout cleanup.
- **Private Supabase Storage** (`finledger-pdfs` and `finledger-brand-assets`) with matching RBAC policies and consistent metadata/storage cleanup.
- **Secure username/password authentication** via Edge Functions (`username-login` and `admin-users`) — zero `service_role` or secret keys in browser files or GitHub.

---

## Project Structure

```text
index.html                              # Complete standalone FinLedger app (safe placeholder config)
config.example.js                       # Copy to config.js with your NEW Supabase URL + Publishable Key
migration.sql                           # Single consolidated SQL setup (27 tables, RPCs, RLS, Storage, Realtime)
package.json                            # Local helper scripts (verify, migrate data, migrate storage)
.gitignore                              # Blocks .env, secrets, and local migration backups
.github/workflows/deploy-pages.yml      # GitHub Pages auto-deploy workflow + secret leak check
supabase/
  config.toml                           # Edge Function gateway configuration
  storage_setup.sql                     # Standalone Storage buckets & RLS policies reference
  functions/
    username-login/index.ts             # Server-side username -> email auth resolver
    admin-users/index.ts                # Admin-only user management (max 9 users)
  migrations/                           # Full historical + 20261229 consolidated upgrade migrations
scripts/
  verify-project.mjs                    # Automated syntax, schema, Realtime, matrix & secret scanner
  migrate-supabase-data.mjs             # Non-destructive OLD -> NEW database copy (--dry-run default)
  migrate-supabase-storage.mjs          # Non-destructive OLD -> NEW Storage copy (--dry-run default)
README.md
```

---

## Step 1 — Create Your NEW Supabase Project

1. Sign in at https://supabase.com and click **New project**.
2. Choose a name, strong database password, and nearest region.
3. Wait until the project finishes provisioning.
4. Go to **Project Settings → API** and copy:
   - **Project URL**: `https://YOUR-PROJECT-REF.supabase.co`
   - **Publishable Key** (`sb_publishable_...` — or legacy `anon` public JWT).  
   *(Never copy or share `service_role` / `sb_secret_...` in `index.html`, `config.js`, or GitHub.)*
5. Go to **Authentication → Sign In / Providers** and **disable public email signups** (recommended so only authorized users can log in).

---

## Step 2 — Run the Database Migration (`migration.sql`)

1. Open **SQL Editor** in your NEW Supabase dashboard.
2. Paste the entire contents of `migration.sql` and click **Run**.
3. This idempotently creates all **27 tables**, triggers, constraints, indexes, RPCs (`resolve_login_profile_by_username`, `allocate_ticket_number`), RLS policies (zero anonymous access), both private Storage buckets (`finledger-pdfs`, `finledger-brand-assets`) with policies, and enables `supabase_realtime` across all **26 shared tables**.
4. Confirm in **Database → Publications → `supabase_realtime`** that all FinLedger tables are checked.

---

## Step 3 — Deploy the Two Edge Functions

Install Supabase CLI locally (https://supabase.com/docs/guides/cli), then run:

```bash
supabase login
supabase link --project-ref YOUR_NEW_PROJECT_REF
supabase functions deploy username-login --no-verify-jwt
supabase functions deploy admin-users --no-verify-jwt
```

Supabase automatically injects `SUPABASE_URL`, `SUPABASE_ANON_KEY`, and `SUPABASE_SERVICE_ROLE_KEY` into the Edge Functions runtime.

---

## Step 4 — Create Your First Admin Account (and Authorized Users)

1. Go to **Authentication → Users → Add user** and create your admin account (e.g. `admin@your-company.com`).
2. Copy the new user's UUID or run this SQL in **SQL Editor**:

```sql
INSERT INTO public.user_profiles (id, username, display_name, email, role, permissions, active)
SELECT
  au.id,
  'admin',
  'Administrator',
  au.email,
  'admin',
  ARRAY[
    'dashboard','executive_analytics','priorities_alerts','decision_center',
    'draft','approvals_center','finance_hub','edi_monitoring','erp_integration',
    'workflow_diagrams','unposted','identification_ie','identification_uk',
    'identification_efs','new_query','query_followup','query_search','master_log',
    'new_request','request_followup','reports_500','documents_vault','audit_trail',
    'suppliers','companies','responsible','teams','charge_types','query_types',
    'statuses','sql_config','admin'
  ]::text[],
  true
FROM auth.users au
WHERE au.email = 'admin@your-company.com'
ON CONFLICT (id) DO NOTHING;
```

3. After logging in as `admin`, you can add up to 8 more authorized users directly inside **Admin Console** (calls the `admin-users` Edge Function).

---

## Step 5 — Configure Credentials & Deploy to GitHub Pages

1. Create a **new GitHub repository** and push all files from this folder to the `main` branch.
2. Provide your **public** Supabase settings using either option:
   - **Option A (Recommended — GitHub Variables):**  
     In GitHub → **Settings → Secrets and variables → Actions → Variables**, add:
     - `SUPABASE_URL` = `https://YOUR-PROJECT-REF.supabase.co`
     - `SUPABASE_PUBLISHABLE_KEY` = `sb_publishable_...`  
     The workflow generates `_site/config.js` automatically during deploy.
   - **Option B (`config.js` in repo):**  
     Copy `config.example.js` to `config.js`, fill in your public URL and Publishable Key, and commit it. (Never put `service_role` or `sb_secret_...` in it.)
3. In GitHub → **Settings → Pages**, set **Source** to **GitHub Actions**.
4. Push to `main` (or trigger **Actions → Deploy FinLedger to GitHub Pages → Run workflow**).

---

## Step 6 — Optional: Migrate Existing Data & Files Safely (OLD → NEW)

Run these scripts **locally only** (Node.js 20+). Default mode is `--dry-run` (read-only preview + local backup in `./migration-backup/`).

```bash
export OLD_SUPABASE_URL="https://OLD-REF.supabase.co"
export OLD_SUPABASE_SERVICE_ROLE_KEY="OLD_SERVICE_KEY"
export NEW_SUPABASE_URL="https://NEW-REF.supabase.co"
export NEW_SUPABASE_SERVICE_ROLE_KEY="NEW_SERVICE_KEY"

# 1. Preview database migration (safe, read-only)
npm run migrate:data -- --dry-run

# 2. Apply database migration (ignore duplicates; never deletes or overwrites)
npm run migrate:data -- --apply

# 3. Preview Storage file migration
npm run migrate:storage -- --dry-run

# 4. Apply Storage file migration (never overwrites existing files)
npm run migrate:storage -- --apply
```

**Important Limitation on Auth Users & Passwords:**  
Supabase does not expose bcrypt password hashes through its REST API, so `auth.users` accounts and passwords **cannot** be automatically cloned by `migrate-supabase-data.mjs`. The script exports a reference copy of `user_profiles` to `migration-backup/user_profiles_export.json` so you can recreate accounts in the NEW Supabase Auth UI (or send password-reset emails) and re-link each profile to its new UUID.

---

## Step 7 — Run Automated Local Verification

```bash
npm run verify
```

---

## Post-Deployment Live Verification Checklist (Use 2 Accounts: Admin + Operator)

1. Login & logout with both accounts (confirm invalid password shows generic error).
2. Open all 32 screens and verify menu permissions match each user's role.
3. Verify master data dropdowns (Suppliers, Companies, Teams, Responsible, Charge Types, Query Types, Statuses).
4. Create a Supplier in Account A → verify it appears in Account B automatically without refreshing.
5. Edit/delete a Supplier in Account B → verify Account A updates automatically.
6. Create a Query (check 10-digit ID `YYMMDD0001`), Draft, and Request in Account A → verify Account B sees them in real time.
7. Change ticket status + add comment + RefAZ → verify Master Case Log and status history sync live to Account B.
8. Edit a Scenario Matrix rule (all 14 columns) as Admin → refresh both browsers and confirm persistence.
9. Upload a PDF and an Excel file into Document Basket in Account A → verify Account B sees, previews, and downloads both files.
10. Delete an unassigned Basket file in Account B → confirm it disappears from Account A and from Storage.
11. Refresh browser & switch tabs/sleep laptop → verify session persists and catch-up sync restores latest state.
12. Verify unauthenticated curl/REST calls using only the publishable key return `0 rows` / `401` / `403` (RLS blocks anonymous access).
13. Verify **no** `service_role` or `sb_secret_` string exists in browser DevTools, `index.html`, `config.js`, or GitHub Actions artifacts.
