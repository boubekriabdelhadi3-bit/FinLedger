#!/usr/bin/env node
/**
 * Safe, non-destructive FinLedger Storage Migration Script (OLD -> NEW Supabase)
 * -----------------------------------------------------------------------------
 * Copies all files in `finledger-pdfs` and `finledger-brand-assets` between
 * Supabase projects without overwriting or deleting existing objects.
 * Runs LOCALLY on your machine (Node.js 20+). NEVER commit keys to GitHub.
 *
 * Required environment variables:
 *   OLD_SUPABASE_URL
 *   OLD_SUPABASE_SERVICE_ROLE_KEY
 *   NEW_SUPABASE_URL
 *   NEW_SUPABASE_SERVICE_ROLE_KEY
 *
 * Usage:
 *   node scripts/migrate-supabase-storage.mjs --dry-run
 *   node scripts/migrate-supabase-storage.mjs --apply
 */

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

const BUCKETS = ['finledger-pdfs', 'finledger-brand-assets'];

async function listPrefix(bucket, prefix = '') {
  const results = [];
  let offset = 0;
  const limit = 100;
  while (true) {
    const res = await fetch(`${OLD_URL}/storage/v1/object/list/${bucket}`, {
      method: 'POST',
      headers: {
        apikey: OLD_KEY,
        Authorization: `Bearer ${OLD_KEY}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ prefix, limit, offset, sortBy: { column: 'name', order: 'asc' } }),
    });
    if (!res.ok) {
      throw new Error(`List ${bucket}/${prefix} failed (${res.status})`);
    }
    const items = await res.json();
    if (!Array.isArray(items) || items.length === 0) break;
    for (const item of items) {
      const fullPath = prefix ? `${prefix}/${item.name}` : item.name;
      if (item.id === null || item.metadata === null) {
        results.push(...(await listPrefix(bucket, fullPath)));
      } else {
        results.push({ path: fullPath, mime: item.metadata?.mimetype || 'application/octet-stream' });
      }
    }
    if (items.length < limit) break;
    offset += limit;
  }
  return results;
}

async function copyObject(bucket, obj) {
  // Download from old
  const dl = await fetch(`${OLD_URL}/storage/v1/object/${bucket}/${encodeURI(obj.path)}`, {
    headers: { apikey: OLD_KEY, Authorization: `Bearer ${OLD_KEY}` },
  });
  if (!dl.ok) throw new Error(`Download failed (${dl.status})`);
  const buf = Buffer.from(await dl.arrayBuffer());

  // Upload to new with x-upsert: false so existing objects are NEVER overwritten
  const up = await fetch(`${NEW_URL}/storage/v1/object/${bucket}/${encodeURI(obj.path)}`, {
    method: 'POST',
    headers: {
      apikey: NEW_KEY,
      Authorization: `Bearer ${NEW_KEY}`,
      'Content-Type': obj.mime,
      'x-upsert': 'false',
    },
    body: buf,
  });
  if (up.status === 409) return 'exists';
  if (!up.ok) {
    const txt = await up.text().catch(() => '');
    throw new Error(`Upload failed (${up.status}): ${txt.slice(0, 200)}`);
  }
  return 'copied';
}

async function main() {
  console.log(`Mode: ${APPLY ? 'APPLY (never overwrites existing files)' : 'DRY-RUN (list only)'}`);
  for (const bucket of BUCKETS) {
    const objs = await listPrefix(bucket);
    console.log(`\nBucket: ${bucket} (${objs.length} file(s))`);
    let copied = 0, exists = 0, errors = 0;
    for (const obj of objs) {
      if (!APPLY) {
        console.log(`  [DRY] ${obj.path} (${obj.mime})`);
        continue;
      }
      try {
        const status = await copyObject(bucket, obj);
        if (status === 'copied') { copied++; console.log(`  [OK]   ${obj.path}`); }
        else { exists++; console.log(`  [SKIP] ${obj.path} (already exists)`); }
      } catch (e) {
        errors++;
        console.error(`  [ERR]  ${obj.path}: ${e.message}`);
      }
    }
    if (APPLY) console.log(`  Summary: copied=${copied}, skipped_existing=${exists}, errors=${errors}`);
  }
}

main().catch((err) => {
  console.error('Storage migration aborted:', err.message);
  process.exit(1);
});
