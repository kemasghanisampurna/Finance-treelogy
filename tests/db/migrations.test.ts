import { beforeAll, describe, expect, it } from "vitest";
import { asUser, createDb, createMember, one, rows, rpc, type Db } from "./harness";

let db: Db;

beforeAll(async () => {
  db = await createDb();
});

describe("migrations", () => {
  it("apply cleanly and seed a usable chart of accounts", async () => {
    const counts = await one<{ accounts: string; links: string; channels: string; products: string }>(
      db,
      `select (select count(*) from public.fin_accounts) as accounts,
              (select count(*) from public.fin_account_links) as links,
              (select count(*) from public.fin_channels) as channels,
              (select count(*) from public.fin_products) as products`,
    );
    expect(Number(counts.accounts)).toBeGreaterThan(60);
    expect(Number(counts.links)).toBe(29);
    expect(Number(counts.channels)).toBe(11);
    expect(Number(counts.products)).toBe(21);
  });

  it("links every seeded role to an existing account and every channel to its accounts", async () => {
    const broken = await rows(
      db,
      `select key from public.fin_account_links l
        where not exists (select 1 from public.fin_accounts a where a.id = l.account_id)`,
    );
    expect(broken).toEqual([]);
    const channels = await rows(
      db,
      `select channel from public.fin_channels
        where receivable_account_id is null or revenue_account_id is null or fee_account_id is null or contact_id is null`,
    );
    expect(channels).toEqual([]);
  });
});

describe("access control", () => {
  it("has row level security on every finance table", async () => {
    const open = await rows(
      db,
      `select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
        where n.nspname = 'public' and c.relkind = 'r' and c.relname like 'fin\\_%' and not c.relrowsecurity`,
    );
    expect(open).toEqual([]);
  });

  it("gives anon no table privilege and no function it can execute", async () => {
    const tables = await rows(
      db,
      `select table_name, privilege_type from information_schema.role_table_grants
        where table_schema = 'public' and table_name like 'fin\\_%' and grantee in ('anon', 'PUBLIC')`,
    );
    expect(tables).toEqual([]);
    const functions = await rows(
      db,
      `select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'public' and p.proname like 'fin\\_%'
          and (has_function_privilege('anon', p.oid, 'execute'))`,
    );
    expect(functions).toEqual([]);
  });

  it("gives signed-in users read-only table access", async () => {
    const writes = await rows(
      db,
      `select table_name, privilege_type from information_schema.role_table_grants
        where table_schema = 'public' and table_name like 'fin\\_%' and grantee = 'authenticated'
          and privilege_type <> 'SELECT'`,
    );
    expect(writes).toEqual([]);
  });

  it("keeps internal helpers out of the API", async () => {
    const exposed = await rows<{ proname: string }>(
      db,
      `select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'public' and p.proname like 'fin\\_\\_%'
          and has_function_privilege('authenticated', p.oid, 'execute')
        order by 1`,
    );
    expect(exposed.map((r) => r.proname)).toEqual([
      "fin__bool", "fin__channel_key", "fin__date", "fin__doc_label", "fin__next_kinds", "fin__num",
      "fin__open_items", "fin__text", "fin__today", "fin__unit_cost", "fin__uuid",
    ]);
  });

  it("pins search_path on every finance function", async () => {
    const loose = await rows(
      db,
      `select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'public' and p.proname like 'fin\\_%'
          and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%')`,
    );
    expect(loose).toEqual([]);
  });

  it("shows a signed-in stranger nothing and lets them change nothing", async () => {
    const stranger = "11111111-1111-1111-1111-111111111111";
    await asUser(db, stranger, async () => {
      expect(await rows(db, "select * from public.fin_accounts")).toEqual([]);
      expect(await rows(db, "select * from public.fin_settings")).toEqual([]);
      await expect(
        rpc(db, "fin_save_contact", JSON.stringify({ name: "X", is_customer: true })),
      ).rejects.toThrow(/Access denied/);
      await expect(rpc(db, "fin_channel_orders", "{}")).rejects.toThrow(/Access denied/);
      await expect(rpc(db, "fin_admin_create_user", "a@b.co", "A", "owner", "Sandi-Uji-12345")).rejects.toThrow(
        /Access denied/,
      );
    });
  });

  it("lets a viewer read but not write, and an accountant write but not administer", async () => {
    const viewer = await createMember(db, "viewer@example.test", "viewer");
    const accountant = await createMember(db, "akuntan@example.test", "accountant");

    await asUser(db, viewer, async () => {
      expect((await rows(db, "select * from public.fin_accounts")).length).toBeGreaterThan(60);
      await expect(
        rpc(db, "fin_save_contact", JSON.stringify({ name: "X", is_customer: true })),
      ).rejects.toThrow(/not allowed/);
    });

    await asUser(db, accountant, async () => {
      const id = await rpc<string>(db, "fin_save_contact", JSON.stringify({ name: "PT Uji", is_supplier: true }));
      expect(id).toMatch(/^[0-9a-f-]{36}$/);
      await expect(rpc(db, "fin_set_lock_date", "2026-10-31")).rejects.toThrow(/not allowed/);
      await expect(
        rpc(db, "fin_admin_create_user", "baru@example.test", "Baru", "viewer", "Sandi-Uji-12345"),
      ).rejects.toThrow(/not allowed/);
    });
  });

  it("invites a user by email with no usable password, and sends the link again on request", async () => {
    type Invite = { user_id: string; email: string; full_name: string; role: string; resent: boolean };
    const first = await rpc<Invite>(db, "fin_admin_invite_user", " Undang@Example.test ", "Tamu Baru", "accountant");
    expect(first).toMatchObject({ email: "undang@example.test", full_name: "Tamu Baru", role: "accountant", resent: false });
    const member = await one<{ must_change_password: boolean; invited: boolean }>(db,
      "select must_change_password, invited_at is not null as invited from public.fin_members where user_id = $1", [first.user_id]);
    expect(member).toEqual({ must_change_password: true, invited: true });
    // The stored password is a random one: neither empty nor anything guessable.
    const pw = await one<{ ok: boolean }>(db,
      "select encrypted_password like '$2%' and encrypted_password <> extensions.crypt('', encrypted_password) as ok from auth.users where id = $1",
      [first.user_id]);
    expect(pw.ok).toBe(true);

    const again = await rpc<Invite>(db, "fin_admin_invite_user", "undang@example.test", "", "");
    expect(again).toMatchObject({ user_id: first.user_id, resent: true });
    expect(Number((await one<{ n: string }>(db, "select count(*) as n from public.fin_members where email = 'undang@example.test'")).n)).toBe(1);

    await expect(rpc(db, "fin_admin_invite_user", "bukan-email", "X", "viewer")).rejects.toThrow(/Invalid email/);
    await expect(rpc(db, "fin_admin_invite_user", "noname@example.test", "  ", "viewer")).rejects.toThrow(/Full name/);

    const accountant = await createMember(db, "akuntan-undang@example.test", "accountant");
    await asUser(db, accountant, async () => {
      await expect(rpc(db, "fin_admin_invite_user", "x@example.test", "X", "viewer")).rejects.toThrow(/not allowed/);
    });
    const admin = await createMember(db, "admin-undang@example.test", "admin");
    await asUser(db, admin, async () => {
      await expect(rpc(db, "fin_admin_invite_user", "boss@example.test", "Boss", "owner")).rejects.toThrow(/Only an owner/);
      expect((await rpc<Invite>(db, "fin_admin_invite_user", "staf-undang@example.test", "Staf", "viewer")).resent).toBe(false);
    });
    await asUser(db, null, async () => {
      await expect(rpc(db, "fin_admin_invite_user", "y@example.test", "Y", "viewer")).rejects.toThrow();
    });
  });

  it("stops a deactivated member at the door", async () => {
    const id = await createMember(db, "keluar@example.test", "accountant");
    await rpc(db, "fin_admin_update_member", id, "Keluar", "accountant", false);
    await asUser(db, id, async () => {
      expect(await rows(db, "select * from public.fin_accounts")).toEqual([]);
      // Their own membership row stays readable so the app can explain why.
      expect(await rows(db, "select is_active from public.fin_members")).toEqual([{ is_active: false }]);
    });
  });
});

describe("user management", () => {
  it("creates a sign-in that GoTrue can verify, and forces a password change", async () => {
    const id = await createMember(db, "Finance.Baru@Example.Test", "accountant");
    const user = await one<{ email: string; ok: boolean; aud: string; confirmed: boolean; tokens: string }>(
      db,
      `select email, aud, email_confirmed_at is not null as confirmed,
              encrypted_password = extensions.crypt('Sandi-Uji-12345', encrypted_password) as ok,
              confirmation_token || recovery_token || email_change_token_new || email_change as tokens
         from auth.users where id = $1`,
      [id],
    );
    expect(user).toEqual({ email: "finance.baru@example.test", aud: "authenticated", confirmed: true, ok: true, tokens: "" });
    const identity = await one<{ provider: string; provider_id: string }>(
      db, "select provider, provider_id from auth.identities where user_id = $1", [id]);
    expect(identity).toEqual({ provider: "email", provider_id: id });
    const member = await one<{ must_change_password: boolean }>(
      db, "select must_change_password from public.fin_members where user_id = $1", [id]);
    expect(member.must_change_password).toBe(true);

    await asUser(db, id, async () => {
      await rpc(db, "fin_ack_password_changed");
    });
    expect(
      (await one<{ must_change_password: boolean }>(
        db, "select must_change_password from public.fin_members where user_id = $1", [id])).must_change_password,
    ).toBe(false);
  });

  it("rejects weak passwords and duplicate e-mails", async () => {
    await expect(rpc(db, "fin_admin_create_user", "lemah@example.test", "L", "viewer", "pendek1")).rejects.toThrow(
      /at least 10/,
    );
    await createMember(db, "dobel@example.test", "viewer");
    await expect(createMember(db, "DOBEL@example.test", "viewer")).rejects.toThrow(/already registered/);
  });

  it("never leaves the books without an active owner", async () => {
    const owner = await createMember(db, "pemilik@example.test", "owner");
    await expect(rpc(db, "fin_admin_update_member", owner, "Pemilik", "admin", true)).rejects.toThrow(
      /at least one active owner/,
    );
    await expect(rpc(db, "fin_admin_update_member", owner, "Pemilik", "owner", false)).rejects.toThrow(
      /at least one active owner/,
    );
  });

  it("lets only an owner create or change admins", async () => {
    const admin = await createMember(db, "admin@example.test", "admin");
    await asUser(db, admin, async () => {
      await expect(
        rpc(db, "fin_admin_create_user", "admin2@example.test", "A", "admin", "Sandi-Uji-12345"),
      ).rejects.toThrow(/Only an owner/);
      const staff = await rpc<string>(
        db, "fin_admin_create_user", "staf@example.test", "Staf", "accountant", "Sandi-Uji-12345");
      expect(staff).toMatch(/^[0-9a-f-]{36}$/);
    });
  });
});

describe("backend gateway (fin__api)", () => {
  const asBackend = async <T>(run: () => Promise<T>): Promise<T> => {
    await db.exec("set session authorization fin_app");
    try {
      return await run();
    } finally {
      await db.exec("reset role; set session authorization postgres; select set_config('request.jwt.claims', '', false);");
    }
  };
  const call = (claims: unknown, sql: string, args: unknown = {}) =>
    rpc<unknown>(db, "fin__api", JSON.stringify(claims), sql, JSON.stringify(args));

  it("gives the backend role nothing of its own", async () => {
    await asBackend(async () => {
      await expect(rows(db, "select * from public.fin_accounts")).rejects.toThrow(/permission denied/);
      await expect(rpc(db, "fin_save_contact", JSON.stringify({ name: "X", is_customer: true }))).rejects.toThrow(
        /permission denied/,
      );
    });
  });

  it("runs an operation as the signed-in member, under row level security", async () => {
    const accountant = await createMember(db, "gateway@example.test", "accountant");
    const viewer = await createMember(db, "gateway-viewer@example.test", "viewer");
    const stranger = "22222222-2222-2222-2222-222222222222";
    const count = "select to_jsonb(count(*)) from public.fin_accounts";
    const save = "select to_jsonb(public.fin_save_contact($1 -> 'p'))";

    await asBackend(async () => {
      expect(Number(await call({ sub: accountant, role: "authenticated" }, count))).toBeGreaterThan(60);
      expect(Number(await call({ sub: stranger, role: "authenticated" }, count))).toBe(0);
      expect(Number(await call({}, count))).toBe(0);

      const id = await call({ sub: accountant, role: "authenticated" }, save, { p: { name: "Via Gateway", is_customer: true } });
      expect(id).toMatch(/^[0-9a-f-]{36}$/);
      await expect(
        call({ sub: viewer, role: "authenticated" }, save, { p: { name: "Tidak Boleh", is_customer: true } }),
      ).rejects.toThrow(/not allowed/);
      await expect(
        call({ sub: stranger, role: "authenticated" }, save, { p: { name: "Tidak Boleh", is_customer: true } }),
      ).rejects.toThrow(/Access denied/);
      // The backend role is never a trusted caller by itself…
      await expect(call({}, "select to_jsonb(public.fin_sync_channel_sales(1))")).rejects.toThrow(/Access denied/);
      // …only an explicit service claim is, which the backend uses for its own scheduled sync.
      expect(await call({ role: "service_role" }, "select public.fin_sync_channel_sales(1)")).toHaveProperty("processed");
    });
    const logged = await rows<{ actor: string }>(
      db, "select actor from public.fin_audit_log where summary = 'New contact Via Gateway'");
    expect(logged).toEqual([{ actor: accountant }]);
  });

  it("really runs a function that returns nothing (the backend's wrapper for void calls)", async () => {
    const admin = await createMember(db, "gateway-admin@example.test", "owner");
    // The exact shape backend/src/ops.rs builds with its done! macro.
    const wrap = (call: string) => `select jsonb_build_object('ok', true, 'result', (${call})::text)`;
    await asBackend(async () => {
      const result = await call({ sub: admin, role: "authenticated" }, wrap("public.fin_set_lock_date(nullif($1->>'date', '')::date)"), { date: "2020-01-31" });
      expect(result).toMatchObject({ ok: true });
    });
    expect(await rows(db, "select lock_date::text from public.fin_settings")).toEqual([{ lock_date: "2020-01-31" }]);
    // The shape used before, kept here as a warning: the planner folds it and skips the call.
    await asBackend(async () => {
      await call({ sub: admin, role: "authenticated" }, "select jsonb_build_object('ok', ((public.fin_set_lock_date(null)) is null) is not null)");
    });
    expect(await rows(db, "select lock_date::text from public.fin_settings")).toEqual([{ lock_date: "2020-01-31" }]);
    await rpc(db, "fin_set_lock_date", null);
  });

  it("is not reachable from the public API roles", async () => {
    const who = await rows<{ r: string; ok: boolean }>(
      db,
      `select r, has_function_privilege(r, 'public.fin__api(jsonb, text, jsonb)', 'execute') as ok
         from unnest(array['anon', 'authenticated', 'fin_app']) r order by r`,
    );
    expect(who).toEqual([
      { r: "anon", ok: false },
      { r: "authenticated", ok: false },
      { r: "fin_app", ok: true },
    ]);
  });
});
