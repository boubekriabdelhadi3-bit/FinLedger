#!/usr/bin/env node
/**
 * Safe, non-destructive FinLedger Database Migration Script (OLD -> NEW Supabase)
 * -----------------------------------------------------------------------------
 * Runs LOCALLY on your machine with Node.js 20+. NEVER run this in a browser or
 * commit .env / service_role keys to GitHub.
 *
 * Required environment variables:
 *   OLD_SUPABASE_URL
 *   OLD_SUPABASE_SERVICE_ROLE_KEY
 *   NEW_SUPABASE_URL
 *   NEW_SUPABASE_SERVICE_ROLE_KEY
 *
 * Usage:
 *   node scripts/migrate-supabase-data.mjs --dry-run   (default; read-only preview)
 *   node scripts/migrate-supabase-data.mjs --apply     (inserts missing rows safely; ignores existing IDs)
 *
 * IMPORTANT LIMITATION ABOUT AUTH USERS:
 *   Supabase REST APIs do NOT export Auth password hashes (bcrypt).
 *   You must create the accounts in your NEW Supabase Dashboard -> Auth -> Users
 *   (or invite them / send password reset links) and map `user_profiles.id` to the
 *   new `auth.users.id` UUIDs. This script intentionally skips `auth.users` and
 *   prints a `user_profiles` reference report to `migration-backup/user_profiles_export.json`.
 */

import fs from 'node:fs';
import path from 'node:path';

const APPLY = process.argv.includes('--apply');
const OLD_URL = (process.env.OLD_SUPABASE_URL || '').replace(/\/+$/, '');
const OLD_KEY = process.env.OLD_SUPABASE_SERVICE_ROLE_KEY || '';
const NEW_URL = (process.env.NEW_SUPABASE_URL || '').replace(/\/+$/, '');
const NEW_KEY = process.env.NEW_SUPABASE_SERVICE_ROLE_KEY || '';

if (!OLD_URL || !OLD_KEY || !NEW_URL || !NEW_KEY) {
  console.error('Missing env vars. Set OLD_SUPABASE_URL, OLD_SUPABASE_SERVICE_ROLE_KEY, NEW_SUPABASE_URL, NEW_SUPABASE_SERVICE_ROLE_KEY.');
  process.exit(1);
}
if (OLD_URL === NEW_URL) {
  console.error('OLD_SUPABASE_URL and NEW_SUPABASE_URL must be different projects.');
  process.exit(1);
}

// Ordered safely for foreign-key dependencies
const TABLES = [
  'app_settings',
  'detail_sql_config',
  'ticket_sequences',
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
  'sql_extract_presets',
];

async function fetchAllRows(baseUrl, key, table) {
  const pageSize = 500;
  let offset = 0;
  const all = [];
  while (true) {
    const url = `${baseUrl}/rest/v1/${table}?select=*&limit=${pageSize}&offset=${offset}`;
    const res = await fetch(url, {
      headers: {
        apikey: key,
        Authorization: `Bearer ${key}`,
        Accept: 'application/json',
      },
    });
    if (res.status === 404) return { missing: true, rows: [] };
    if (!res.ok) {
      const txt = await res.text().catch(() => '');
      throw new Error(`Read ${table} failed (${res.status}): ${txt.slice(0, 200)}`);
    }
    const rows = await res.json();
    if (!Array.isArray(rows) || rows.length === 0) break;
    all.push(...rows);
    if (rows.length < pageSize) break;
    offset += pageSize;
  }
  return { missing: false, rows: all };
}

async function upsertIgnoreDuplicates(baseUrl, key, table, rows) {
  const chunkSize = 200;
  const conflictCol = table === 'ticket_sequences' ? 'seq_key' : 'id';
  let written = 0;
  for (let i = 0; i < rows.length; i += chunkSize) {
    const chunk = rows.slice(i, i + chunkSize);
    const url = `${baseUrl}/rest/v1/${table}?on_conflict=${conflictCol}`;
    const res = await fetch(url, {
      method: 'POST',
      headers: {
        apikey: key,
        Authorization: `Bearer ${key}`,
        'Content-Type': 'application/json',
        Prefer: 'resolution=ignore-duplicates,return=minimal',
      },
      body: JSON.stringify(chunk),
    });
    if (!res.ok) {
      const txt = await res.text().catch(() => '');
      throw new Error(`Insert ${table} failed (${res.status}): ${txt.slice(0, 300)}`);
    }
    written += chunk.length;
  }
  return written;
}

async function main() {
  const backupDir = path.resolve('migration-backup');
  fs.mkdirSync(backupDir, { recursive: true });
  console.log(`Mode: ${APPLY ? 'APPLY (ignore duplicates; never deletes/overwrites)' : 'DRY-RUN (read-only preview)'}`);

  // Export user_profiles reference only (never tries to migrate auth.users passwords)
  try {
    const profs = await fetchAllRows(OLD_URL, OLD_KEY, 'user_profiles');
    if (!profs.missing) {
      fs.writeFileSync(path.join(backupDir, 'user_profiles_export.json'), JSON.stringify(profs.rows, null, 2));
      console.log(`user_profiles: exported ${profs.rows.length} reference record(s) to migration-backup/user_profiles_export.json (re-link UUIDs after creating Auth users in new project).`);
    }
  } catch (e) {
    console.warn('user_profiles reference export skipped:', e.message);
  }

  for (const table of TABLES) {
    const { missing, rows } = await fetchAllRows(OLD_URL, OLD_KEY, table);
    if (missing) {
      console.log(`  [SKIP] ${table}: not present in source project`);
      continue;
    }
    fs.writeFileSync(path.join(backupDir, `${table}.json`), JSON.stringify(rows, null, 2));
    if (!APPLY || rows.length === 0) {
      console.log(`  [${APPLY ? 'EMPTY' : 'DRY'}] ${table}: ${rows.length} row(s) backed up locally`);
      continue;
    }
    try {
      const n = await upsertIgnoreDuplicates(NEW_URL, NEW_KEY, table, rows);
      console.log(`  [OK]   ${table}: submitted ${n} row(s) (existing IDs preserved)`);
    } catch (e) {
      console.error(`  [ERR]  ${table}: ${e.message}`);
    }
  }
  console.log('\nDone. Local JSON backups saved under ./migration-backup/ (gitignored).');
}

main().catch((err) => {
  console.error('Migration aborted:', err.message);
  process.exit(1);
});
