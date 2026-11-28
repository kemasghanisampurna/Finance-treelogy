import { expect, it } from "vitest";

import { createDb, rows } from "./harness";

/**
 * Prints fingerprints of what the migrations create. Run the same queries
 * against a deployed database to prove it matches the tested migrations:
 *   npx vitest run tests/db/fingerprint.test.ts --disable-console-intercept
 */
export const FINGERPRINT_SQL = `
  select 'functions' as what, count(*)::text as n,
         md5(string_agg(p.proname || ':' || md5(p.prosrc) || ':' || p.prosecdef, ',' order by p.proname, p.oid::regprocedure::text)) as hash
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname like 'fin\\_%'
  union all
  select 'columns', count(*)::text,
         md5(string_agg(table_name || '.' || column_name || ':' || data_type || ':' || is_nullable, ',' order by table_name, ordinal_position))
    from information_schema.columns where table_schema = 'public' and table_name like 'fin\\_%'
  union all
  select 'accounts', count(*)::text, md5(string_agg(code || ':' || name || ':' || category || ':' || is_system, ',' order by code))
    from public.fin_accounts
  union all
  select 'links', count(*)::text, md5(string_agg(l.key || ':' || a.code, ',' order by l.key))
    from public.fin_account_links l join public.fin_accounts a on a.id = l.account_id
  union all
  select 'channels', count(*)::text, md5(string_agg(c.channel || ':' || r.code || ':' || c.earns_revenue || ':' || c.term_days, ',' order by c.channel))
    from public.fin_channels c join public.fin_accounts r on r.id = c.receivable_account_id
  union all
  select 'products', count(*)::text, md5(string_agg(sku || ':' || kind, ',' order by sku)) from public.fin_products
  union all
  select 'components', count(*)::text, md5(string_agg(b.sku || '>' || c.sku, ',' order by b.sku, c.sku))
    from public.fin_product_components pc
    join public.fin_products b on b.id = pc.bundle_id join public.fin_products c on c.id = pc.component_id
  union all
  select 'policies', count(*)::text, md5(string_agg(tablename || ':' || policyname || ':' || cmd, ',' order by tablename, policyname))
    from pg_policies where schemaname = 'public' and tablename like 'fin\\_%'
`;

it("prints the schema fingerprint", async () => {
  const db = await createDb();
  const result = await rows<{ what: string; n: string; hash: string }>(db, FINGERPRINT_SQL);
  console.log(JSON.stringify(result));
  expect(result).toHaveLength(8);
});
