/**
 * A throwaway Postgres (PGlite, in-process) dressed up like the Supabase
 * project the migrations target: the same roles, the same auth helpers, the
 * same default privileges, and the omnichannel tables finance reads from.
 *
 * The migrations in supabase/migrations are applied unchanged, so what passes
 * here is exactly what gets applied to the real database.
 */
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { PGlite } from "@electric-sql/pglite";
import { pgcrypto } from "@electric-sql/pglite/contrib/pgcrypto";

const MIGRATIONS_DIR = process.env.FIN_MIGRATIONS_DIR ?? join(process.cwd(), "supabase", "migrations");

const SUPABASE_LIKE = /* sql */ `
  create role anon nologin;
  create role authenticated nologin;
  create role service_role nologin bypassrls;
  create role authenticator noinherit login;
  grant anon, authenticated, service_role to authenticator;

  create schema extensions;
  create extension pgcrypto schema extensions;
  grant usage on schema extensions to anon, authenticated, service_role;

  create schema auth;
  grant usage on schema auth to anon, authenticated, service_role;
  create function auth.uid() returns uuid language sql stable as $$
    select nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub', '')::uuid
  $$;
  create function auth.role() returns text language sql stable as $$
    select nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role'
  $$;
  create table auth.users (
    instance_id uuid, id uuid primary key, aud varchar, role varchar, email varchar,
    encrypted_password varchar, email_confirmed_at timestamptz,
    raw_app_meta_data jsonb, raw_user_meta_data jsonb, created_at timestamptz, updated_at timestamptz,
    confirmation_token varchar, recovery_token varchar, email_change_token_new varchar, email_change varchar,
    deleted_at timestamptz
  );
  create table auth.identities (
    id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users (id) on delete cascade,
    provider_id text not null, provider text not null, identity_data jsonb not null,
    last_sign_in_at timestamptz, created_at timestamptz, updated_at timestamptz
  );

  -- Supabase hands every new object in public to the API roles by default.
  -- The migrations must take that back themselves; these lines make the test
  -- fail if they do not.
  grant usage on schema public to anon, authenticated, service_role;
  alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
  alter default privileges in schema public grant all on functions to anon, authenticated, service_role;
  alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;

  -- Omnichannel tables, as they exist in production (service role only).
  create table public.orders (
    channel text not null, id text not null, created_at timestamptz not null, stage text not null,
    status text not null default '', total bigint not null default 0, buyer text not null default '',
    buyer_email text not null default '', tracking text not null default '', carrier text not null default '',
    items integer not null default 0, payload jsonb not null, fetched_at timestamptz not null,
    source text not null default 'unknown', first_seen_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    primary key (channel, id)
  );
  create table public.order_lines (
    channel text not null, order_id text not null, line_no integer not null, sku text,
    raw_sku text not null default '', name text not null default '', qty integer not null,
    unit_price bigint not null default 0, unit_discount bigint not null default 0,
    created_at timestamptz not null, stage text not null,
    primary key (channel, order_id, line_no),
    foreign key (channel, order_id) references public.orders (channel, id) on delete cascade
  );
  alter table public.orders enable row level security;
  alter table public.order_lines enable row level security;
  revoke all on public.orders, public.order_lines from anon, authenticated;
`;

export type Db = PGlite;

export async function createDb(): Promise<Db> {
  const db = new PGlite({ extensions: { pgcrypto } });
  await db.exec(SUPABASE_LIKE);
  for (const file of readdirSync(MIGRATIONS_DIR).filter((f) => f.endsWith(".sql")).sort()) {
    try {
      await db.exec(readFileSync(join(MIGRATIONS_DIR, file), "utf8"));
    } catch (error) {
      throw new Error(`Migration ${file} failed: ${(error as Error).message}`);
    }
  }
  return db;
}

/** Run as a signed-in API user, the way PostgREST would. */
export async function asUser<T>(db: Db, userId: string | null, run: () => Promise<T>): Promise<T> {
  const claims = userId ? { sub: userId, role: "authenticated" } : { role: "anon" };
  await db.exec(`
    set session authorization authenticator;
    set role ${userId ? "authenticated" : "anon"};
    select set_config('request.jwt.claims', '${JSON.stringify(claims)}', false);
  `);
  try {
    return await run();
  } finally {
    await db.exec(`
      reset role;
      set session authorization postgres;
      select set_config('request.jwt.claims', '', false);
    `);
  }
}

export async function rows<T = Record<string, unknown>>(db: Db, sql: string, params: unknown[] = []): Promise<T[]> {
  return (await db.query<T>(sql, params)).rows;
}

export async function one<T = Record<string, unknown>>(db: Db, sql: string, params: unknown[] = []): Promise<T> {
  const result = await rows<T>(db, sql, params);
  if (result.length !== 1) throw new Error(`Expected one row, got ${result.length}: ${sql}`);
  return result[0];
}

/** Call a finance RPC with a JSON payload and return its scalar result. */
export async function rpc<T = unknown>(db: Db, fn: string, ...args: unknown[]): Promise<T> {
  const placeholders = args.map((_, i) => `$${i + 1}`).join(", ");
  const result = await db.query<Record<string, T>>(`select public.${fn}(${placeholders}) as result`, args);
  return result.rows[0].result;
}

export async function accountId(db: Db, code: string): Promise<string> {
  return (await one<{ id: string }>(db, "select id from public.fin_accounts where code = $1", [code])).id;
}

export async function balance(db: Db, code: string): Promise<number> {
  const row = await one<{ b: string }>(
    db,
    `select coalesce(sum(l.debit - l.credit), 0) as b
       from public.fin_journal_lines l join public.fin_accounts a on a.id = l.account_id
      where a.code = $1 and not l.is_void`,
    [code],
  );
  return Number(row.b);
}

export async function createMember(db: Db, email: string, role: string): Promise<string> {
  return rpc<string>(db, "fin_admin_create_user", email, email.split("@")[0], role, "Sandi-Uji-12345");
}

type OrderLine = { sku: string | null; qty: number; unitPrice: number; unitDiscount?: number; name?: string };

export async function putOrder(
  db: Db,
  order: {
    channel: string;
    id: string;
    createdAt: string;
    stage: string;
    total?: number;
    shipping?: number;
    source?: string;
    customer?: string;
    buyer?: string;
    lines: OrderLine[];
  },
): Promise<void> {
  const payload = {
    source: order.source,
    customer: order.customer,
    finance: { shipping: order.shipping ?? 0 },
  };
  const total = order.total ?? order.lines.reduce((s, l) => s + (l.unitPrice - (l.unitDiscount ?? 0)) * l.qty, 0);
  await db.query(
    `insert into public.orders (channel, id, created_at, stage, total, buyer, payload, fetched_at, updated_at)
     values ($1, $2, $3, $4, $5, $6, $7, now(), clock_timestamp())
     on conflict (channel, id) do update
        set stage = excluded.stage, total = excluded.total, payload = excluded.payload,
            created_at = excluded.created_at, updated_at = clock_timestamp()`,
    [order.channel, order.id, order.createdAt, order.stage, total, order.buyer ?? "", JSON.stringify(payload)],
  );
  await db.query("delete from public.order_lines where channel = $1 and order_id = $2", [order.channel, order.id]);
  let n = 0;
  for (const line of order.lines) {
    n += 1;
    await db.query(
      `insert into public.order_lines (channel, order_id, line_no, sku, name, qty, unit_price, unit_discount, created_at, stage)
       values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)`,
      [order.channel, order.id, n, line.sku, line.name ?? line.sku ?? "", line.qty, line.unitPrice,
       line.unitDiscount ?? 0, order.createdAt, order.stage],
    );
  }
}
