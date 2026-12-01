# Treelogy Finance

Pembukuan (akuntansi berpasangan) untuk tim finance Treelogy, alurnya mengikuti Mekari Jurnal.
Live di **https://finance.treelogy-services.my.id**.

Datanya satu database dengan dashboard omnichannel (Supabase project `omnichannel`). Finance hanya
**membaca** tabel `orders` / `order_lines`; semua data finance ada di tabel `fin_*` di skema `public`.

```
browser ──► nginx (TLS) ──► /api/*  ──► Rust API (Axum, 127.0.0.1:3500) ──► Supabase Postgres (pooler 6543)
                       └──► lainnya ──► Astro SSR  (Node, 127.0.0.1:3510) ──► Rust API (loopback)
```

| Folder | Isi |
|---|---|
| `supabase/migrations/` | Skema `fin_*`, fungsi buku besar, RLS, hak akses, seed bagan akun |
| `backend/` | API Rust: satu statement per request, cache Moka, auth Supabase (cookie HttpOnly) |
| `web/` | Aplikasi Astro + React islands + Tailwind |
| `tests/db/` | Tes migrasi di Postgres dalam-proses (PGlite) |
| `tests/e2e/flow.mjs` | Uji alur API + halaman (hanya ke server lokal) |
| `deploy/` | Unit systemd, konfigurasi nginx, skrip deploy |
| `scripts/` | Database lokal untuk pengembangan, pembuat kredensial `fin_app` |

## Cara kerja buku besar

- Semua penulisan lewat fungsi `fin_*` (SECURITY DEFINER) yang memeriksa peran, tanggal tutup buku, dan
  keseimbangan debit = kredit (dijaga juga oleh trigger yang ditunda sampai commit).
- Pengguna hanya bisa membaca tabel (RLS). Peran: Pemilik, Admin, Akuntan, Pembaca.
- **Penjualan omnichannel** dibukukan otomatis setiap 5 menit (dan tombol *Sinkronkan*): pesanan yang sudah
  dibayar dan tanggalnya ≥ *mulai pembukuan* → Dr Piutang kanal / Cr Penjualan, plus HPP bila harga pokok
  produk sudah diisi. Pesanan yang batal dibalik otomatis.
- **Pencairan** marketplace: Dr Bank (dana bersih) + Dr biaya-biaya / Cr Piutang kanal.

## Setup awal di aplikasi (sekali, oleh Pemilik)

1. **Pengaturan → Perusahaan**: cek *mulai pembukuan* (sekarang 1 Nov 2026) dan status PKP.
2. **Produk**: isi HPP per produk, lalu *Hitung ulang HPP* agar penjualan yang sudah dibukukan ikut ber-HPP.
3. **Daftar Akun → Saldo awal**: isi saldo kas/bank, persediaan, hutang, dsb. per tanggal mulai pembukuan.
4. **Penjualan → Pencairan**: catat setiap pencairan dana marketplace agar piutang kanal berkurang.
5. **Pengaturan → Pengguna**: **+ Invite user** — anggota baru menerima email berisi link sekali pakai (berlaku
   satu jam) dan membuat sandinya sendiri; *Resend invite* / *Send password link* mengirim link baru. Cadangan:
   *Add with password* (sandi sementara, wajib diganti saat masuk pertama). Undangan butuh `SUPABASE_SECRET_KEY`
   dan `SMTP_*` di `/etc/treelogy-finance/api.env`; `deploy/deploy.sh` menyalinnya dari env omnichannel bila belum ada.

### Link atur kata sandi lewat email

Untuk anggota yang lupa sandi (termasuk Pemilik, yang tidak punya admin di atasnya), kirim link sekali pakai
yang berlaku satu jam. Link membuka `/atur-sandi`, menyetel sandi baru, lalu langsung masuk. Email dikirim
lewat akun SMTP omnichannel, jadi skripnya dijalankan dengan environment omnichannel di VPS:

```sh
scp scripts/send-password-link.mjs treelogy-vps:/tmp/
ssh treelogy-vps 'sudo systemd-run --quiet --wait --pipe --collect -p User=treelogy -p Group=treelogy \
  -p WorkingDirectory=/opt/treelogy/app -p EnvironmentFile=/etc/treelogy/env \
  /usr/bin/node /tmp/send-password-link.mjs nama@treelogy.com; rm -f /tmp/send-password-link.mjs'
```

Hanya anggota aktif yang dikirimi link. Email reset bawaan Supabase tidak dipakai (Site URL project tidak diatur).

## Pengembangan lokal

Butuh Node 24+, Rust stable. Database lokal dalam memori (tidak menyentuh produksi):

```bash
npm install && (cd web && npm install)
DEV_USER_ID=<uuid> DEV_USER_EMAIL=<email> node scripts/dev-db.mjs          # Postgres lokal :5433
cd backend && DATABASE_URL='postgres://fin_app@127.0.0.1:5433/postgres?sslmode=disable' \
  DB_MAX_CONNECTIONS=4 DB_MIN_CONNECTIONS=1 cargo run                     # API :8787
cd web && npm run dev                                                     # web :4321
```

Tes:

```bash
npm run test:db                                   # 76 tes migrasi + semua op API
cd backend && cargo fmt --check && cargo clippy --release -- -D warnings && cargo test
cd web && npx astro check && npx vitest run
node tests/e2e/flow.mjs <cookie-jar>              # hanya ke 127.0.0.1
```

`backend/.env` (tidak di-commit) memuat `DATABASE_URL` role `fin_app`, `SUPABASE_URL`,
`SUPABASE_PUBLISHABLE_KEY`, `CACHE_HOOK_SECRET`. Buat ulang kata sandi role dengan `npm run db:credentials`.

## Deploy

```bash
deploy/deploy.sh            # cek → build (API dikompilasi-silang ke Linux) → upload → restart → health check
deploy/deploy.sh --setup    # hanya pertama kali: user sistem, unit systemd, situs nginx, sertifikat TLS
```

Butuh alias SSH `treelogy-vps` (sudo) serta `zig` + `cargo-zigbuild` di mesin lokal. Server tidak perlu
kompiler maupun kode sumber.

| Di server | |
|---|---|
| `/opt/treelogy-finance/api/` | biner API (+ `.prev` untuk rollback) |
| `/opt/treelogy-finance/web/` | hasil build Astro |
| `/etc/treelogy-finance/api.env` | konfigurasi API (rahasia, mode 640) |
| `treelogy-finance-api` / `treelogy-finance-web` | layanan systemd (`journalctl -u …`) |
| `/etc/nginx/sites-available/finance.treelogy-services.my.id` | situs nginx (TLS oleh certbot) |

Migrasi database **tidak** dijalankan oleh skrip deploy: terapkan file baru di `supabase/migrations/`
ke project Supabase (SQL editor atau MCP) sebelum men-deploy kode yang membutuhkannya.

## Kinerja

Database ada di Singapura (project `omnichannel-sg`, ref `ungdqnpagwvtzmjazzos`, sejak 28 Nov 2026;
sebelumnya Sydney, ±235 ms); dari VPS satu bolak-balik ±20 ms. Cara pindahnya ada di
`deploy/region-migration/RUNBOOK.md`. Meski sudah dekat, API tetap mengirim tiap operasi sebagai
**satu** statement dalam satu bolak-balik (`DB_SINGLE_ROUND_TRIP=true`: protokol simple dengan literal
dollar-quote bertag acak, lihat `backend/src/db.rs`), koneksi pool selalu hangat dan hanya di-ping bila
menganggur > 60 detik, data master di-cache di memori, dan respons dikompresi Brotli/Zstd.
