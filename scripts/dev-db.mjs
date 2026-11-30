#!/usr/bin/env node
/**
 * A local, in-memory database for development: the real migrations applied to
 * PGlite, served over the Postgres wire protocol so the Rust API can connect.
 * Nothing here touches the production database. Sign-in still goes through
 * Supabase Auth, so pass the id of the account you sign in with:
 *
 *   DEV_USER_ID=<auth user id> DEV_USER_EMAIL=<email> node scripts/dev-db.mjs
 *   # then, in backend/:
 *   DATABASE_URL=postgres://fin_app@127.0.0.1:5433/postgres?sslmode=disable cargo run
 *
 * The data is gone when the process stops.
 */
import { PGLiteSocketServer } from "@electric-sql/pglite-socket";

import { createDb, putOrder } from "../tests/db/harness.ts";

const port = Number(process.env.DEV_DB_PORT ?? 5433);
const userId = process.env.DEV_USER_ID;
const email = process.env.DEV_USER_EMAIL ?? "dev@example.test";

const db = await createDb();

if (userId) {
  await db.query(
    `insert into auth.users (id, email, aud, role) values ($1, $2, 'authenticated', 'authenticated');`,
    [userId, email],
  );
  await db.query(
    `insert into public.fin_members (user_id, email, full_name, role) values ($1, $2, 'Pengembang Lokal', 'owner')`,
    [userId, email],
  );
}

// A month of sample sales so every screen has something to show.
const day = (offset) => new Date(Date.now() + 8 * 3600_000 + offset * 86_400_000).toISOString().slice(0, 10);
await db.query(`select public.fin_save_settings($1)`, [JSON.stringify({ books_start_date: day(-45) })]);
await db.exec(`
  update public.fin_products set unit_cost = 95000,  sell_price = 565000  where sku = 'OMC-90-001';
  update public.fin_products set unit_cost = 170000, sell_price = 1130000 where sku = 'OMC-180-001';
  update public.fin_products set unit_cost = 80000,  sell_price = 585000  where sku = 'OMO-30-001';
  update public.fin_products set unit_cost = 60000,  sell_price = 455000  where sku = 'OMP-45-001';
  update public.fin_products set unit_cost = 12000 where sku = 'Mystery-Gift';
`);
const catalog = [["OMC-90-001", 565000], ["OMC-180-001", 1130000], ["OMO-30-001", 585000], ["OMP-45-001", 455000], ["Inside-Out-Protocol", 1150000]];
const channels = ["shopify", "shopee", "tokopedia", "tiktok_shop"];
let n = 0;
for (let offset = -40; offset <= 0; offset += 1) {
  for (const channel of channels) {
    n += 1;
    const [sku, price] = catalog[n % catalog.length];
    await putOrder(db, {
      channel,
      id: `${channel.slice(0, 3).toUpperCase()}-${10000 + n}`,
      createdAt: `${day(offset)}T05:00:00Z`,
      stage: n % 11 === 0 ? "cancelled" : n % 7 === 0 ? "to_ship" : "completed",
      shipping: channel === "shopify" && n % 3 === 0 ? 15000 : 0,
      buyer: `Pembeli ${n}`,
      lines: [{ sku, qty: 1 + (n % 2), unitPrice: price, unitDiscount: n % 4 === 0 ? 50000 : 0, name: sku }],
    });
  }
}
await putOrder(db, {
  channel: "manual", id: "CS-0001", createdAt: `${day(-12)}T05:00:00Z`, stage: "completed", source: "CS",
  customer: "Toko Sehat Alami", lines: [{ sku: "OMC-180-001", qty: 12, unitPrice: 1130000, unitDiscount: 230000 }],
});
await db.exec(`update public.orders set updated_at = updated_at - interval '1 hour'`);
for (let i = 0; i < 20; i += 1) {
  const { rows } = await db.query(`select public.fin_sync_channel_sales(500) as r`);
  if (rows[0].r.caught_up) break;
}

// From here on every connection is the least-privileged backend role, as in production.
await db.exec(`set session authorization fin_app`);

const server = new PGLiteSocketServer({ db, port, host: "127.0.0.1", maxConnections: 16 });
await server.start();
console.log(`dev database ready on 127.0.0.1:${port} (${n + 1} sample orders${userId ? `, owner ${email}` : ""})`);

const stop = async () => {
  await server.stop();
  await db.close();
  process.exit(0);
};
process.on("SIGINT", stop);
process.on("SIGTERM", stop);
