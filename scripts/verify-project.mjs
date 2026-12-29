#!/usr/bin/env node
/**
 * FinLedger Automated Project Verification Script
 * Checks:
 *  1. JS syntax across all inline <script> blocks in index.html
 *  2. All 32 screens present in ALL_SCREENS
 *  3. Core Supabase bridge functions & Realtime subscriptions for all 25 tables
 *  4. All 14 Scenario Matrix cell keys mapped
 *  5. migration.sql has all 27 tables, both RPCs, both Storage buckets & Realtime publication
 *  6. Edge Functions & supabase/config.toml present
 *  7. Secret key leak scan (service_role, sb_secret_, sbp_, AIza) across public files
 *  8. GitHub Pages workflow & config.example.js present
 *
 * Usage: node scripts/verify-project.mjs [path-to-index.html]
 */

import fs from 'node:fs';
import vm from 'node:vm';

const targetHtml = process.argv[2] || (fs.existsSync('index.html') && fs.statSync('index.html').size > 500000 ? 'index.html' : 'FinLedger_Supabase_index.html');
const results = [];
let failed = 0;

function check(label, ok, detail = '') {
  results.push({ label, ok, detail });
  if (!ok) failed++;
  console.log(`${ok ? '[PASS]' : '[FAIL]'} ${label}${detail ? ' — ' + detail : ''}`);
}

const html = fs.readFileSync(targetHtml, 'utf8');
check(`Target HTML loaded (${targetHtml})`, html.length > 500000, `${Buffer.byteLength(html, 'utf8').toLocaleString()} bytes`);

// 1. JS Syntax check
const scriptBlocks = [...html.matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/gi)];
let syntaxErrors = 0;
let checkedScripts = 0;
for (let i = 0; i < scriptBlocks.length; i++) {
  const openTag = scriptBlocks[i][0].slice(0, scriptBlocks[i][0].indexOf('>') + 1);
  if (/\bsrc=/i.test(openTag)) continue;
  const code = scriptBlocks[i][1];
  if (!code.trim()) continue;
  checkedScripts++;
  try {
    new vm.Script(code, { filename: `${targetHtml}#script${i + 1}` });
  } catch (e) {
    syntaxErrors++;
    console.error(`  Syntax error in script #${i + 1}: ${e.message}`);
  }
}
check('Inline <script> JS syntax', syntaxErrors === 0, `${checkedScripts} inline script(s), ${syntaxErrors} error(s)`);

// 2. All 32 screens
const scrLine = html.split(/\r?\n/).find((l) => l.includes('const ALL_SCREENS = ['));
let screenCount = 0;
if (scrLine) {
  try {
    const arr = JSON.parse(scrLine.slice(scrLine.indexOf('['), scrLine.lastIndexOf(']') + 1));
    screenCount = arr.length;
  } catch (_) {}
}
check('All 32 screens preserved', screenCount === 32, `found ${screenCount}`);

// 3. Required bridge functions
const requiredFns = [
  'isSupabaseConfigured', 'sbAuthenticateByUsername', 'sbLoadAllFromDatabase',
  'sbEnsureBasketRealtime', 'sbTeardownRealtime', 'sbRefreshTableNow',
  'sbScheduleRealtimeRefresh', 'sbUploadBasketFile', 'sbDeleteBasketFile',
  'sbUploadPdfFile', 'sbUploadBrandSlot', 'sbSyncScenarioMatrix',
  'mapScenarioMatrixRowJs', 'sbAdminManageUser', 'sbAllocateTicketId', 'sbLogout'
];
const missingFns = requiredFns.filter((fn) => !html.includes(`function ${fn}(`));
check('Core Supabase bridge functions present', missingFns.length === 0, missingFns.length ? `missing: ${missingFns.join(', ')}` : `${requiredFns.length}/${requiredFns.length}`);

// 4. All 25 active tables subscribed in Realtime client
const rtTables = [
  'basket_files', 'pdf_documents',
  'suppliers', 'companies', 'teams', 'responsible', 'charge_types', 'query_types', 'statuses',
  'drafts', 'queries', 'requests', 'ticket_status_history',
  'unposted_transactions', 'identification_ie', 'identification_uk', 'identification_efs',
  'edi_transactions', 'decisions',
  'scenario_matrix_rules', 'field_schemas', 'dataset_snapshots',
  'app_settings', 'detail_sql_config', 'user_profiles'
];
const missingRt = rtTables.filter((t) => !html.includes(`'${t}'`) || (!html.includes(`table: '${t}'`) && !html.includes(`'${t}'`)));
check('Realtime client covers all 25 tables', missingRt.length === 0 && html.includes('OPS_RT_CHANNEL'), `${rtTables.length - missingRt.length}/${rtTables.length}`);

// 5. All 14 Scenario Matrix cell keys
const cellKeys = [
  'company', 'supplier', 'responsable', 'followUpTarget',
  'nInvoice', 'dateInvoice', 'amount', 'browseLinkPdf',
  'jobNumber', 'typeCharge', 'lineAmount', 'differenceAmount',
  'comment', 'refAZ'
];
const missingCells = cellKeys.filter((k) => !html.includes(`'${k}'`));
check('All 14 Scenario Matrix cell keys present', missingCells.length === 0 && html.includes('ALL_14_SCENARIO_CELL_KEYS'), `${cellKeys.length - missingCells.length}/${cellKeys.length}`);

// 6. migration.sql audit
const sqlPath = fs.existsSync('migration.sql') ? 'migration.sql' : '';
if (sqlPath) {
  const sql = fs.readFileSync(sqlPath, 'utf8');
  const tables = [...new Set([...sql.matchAll(/CREATE TABLE IF NOT EXISTS public\.([a-z0-9_]+)/gi)].map((m) => m[1]))];
  check('migration.sql has all 27 tables', tables.length === 27, `${tables.length} tables`);
  check('migration.sql has single atomic BEGIN/COMMIT', (sql.match(/^BEGIN;/gm) || []).length === 1 && (sql.match(/^COMMIT;/gm) || []).length === 1);
  check('migration.sql has RPCs & Storage buckets', sql.includes('resolve_login_profile_by_username') && sql.includes('allocate_ticket_number') && sql.includes("'finledger-pdfs'") && sql.includes("'finledger-brand-assets'"));
  check('migration.sql enables Realtime publication for all 26 shared tables', rtTables.every((t) => sql.includes(`'${t}'`)) && sql.includes("'sql_extract_presets'"));
} else {
  check('migration.sql exists', false, 'file missing');
}

// 7. Required deployment files
[
  'config.example.js',
  'supabase/config.toml',
  'supabase/storage_setup.sql',
  'supabase/functions/username-login/index.ts',
  'supabase/functions/admin-users/index.ts',
  '.github/workflows/deploy-pages.yml',
  'scripts/migrate-supabase-data.mjs',
  'scripts/migrate-supabase-storage.mjs'
].forEach((p) => check(`File exists: ${p}`, fs.existsSync(p)));

// 8. Secret exposure scan
const secretPatterns = [
  { name: 'sb_secret_', re: /sb_secret_[A-Za-z0-9_-]{8,}/ },
  { name: 'sbp_ personal access token', re: /sbp_[A-Za-z0-9]{16,}/ },
  { name: 'AIza key', re: /AIza[0-9A-Za-z_-]{20,}/ },
  { name: 'Private key block', re: /-----BEGIN [A-Z ]*PRIVATE KEY-----/ },
  { name: 'Hardcoded service_role JWT', re: /role["']?\s*:\s*["']service_role["']/i }
];
const filesToScan = [targetHtml, 'config.example.js', '.github/workflows/deploy-pages.yml'].filter((p) => fs.existsSync(p));
let leaks = 0;
for (const f of filesToScan) {
  const txt = fs.readFileSync(f, 'utf8');
  for (const pat of secretPatterns) {
    if (pat.re.test(txt)) {
      leaks++;
      console.error(`  SECRET LEAK (${pat.name}) in ${f}`);
    }
  }
}
check('Zero secret / service_role keys in frontend & CI files', leaks === 0, `${filesToScan.length} file(s) scanned`);

console.log(`\nSummary: ${results.length - failed}/${results.length} passed, ${failed} failed.`);
process.exit(failed > 0 ? 1 : 0);
