# Pindah database Supabase: Sydney → Singapura

Satu database dipakai bersama oleh **omnichannel** (`treelogy.service` + timer-timernya) dan
**Treelogy Finance**. Sudah dijalankan pada **28 Nov 2026, 22.56–22.58 WITA** (downtime ±1,5 menit).

| | Lama | Baru |
|---|---|---|
| Project | `omnichannel` · `ylkdmznaqnfeviqptrxi` · Sydney | `omnichannel-sg` · `ungdqnpagwvtzmjazzos` · Singapura |
| Pooler | `aws-0-ap-southeast-2.pooler.supabase.com` | `aws-1-ap-southeast-1.pooler.supabase.com` |
| Bolak-balik dari VPS | ±235 ms | ±20 ms |

## Hasil

- `verify` setelah freeze: **IDENTIK** — 33 tabel, 53.074 baris (11.790 pesanan), checksum isi setiap
  baris, skema, fungsi, policy, hak akses tabel/fungsi/default, role `fin_app`, ekstensi.
- Project lama tidak ditulis lagi sejak freeze (checksum `orders` tidak berubah setelah switch).
- `catchup` membaca ulang 917 pesanan 7 hari terakhir dari TikTok/Tokopedia, Shopee, Shopify:
  0 pesanan hilang, 0 status/total berbeda; satu pesanan baru (Shopify #14623) masuk 22.58.41.
- Advisor keamanan project baru sama persis dengan project lama.

## Cara kerja (`migrate.sh <langkah>`, dari laptop)

Kredensial: `~/.config/treelogy-finance/migrate-sg.env` (mode 600; `OLD_DB_URL`, `NEW_DB_URL` = URI
*Session pooler* port 5432, `NEW_SECRET_KEY`). Dibaca apa adanya — sandi dengan `$`/`?` aman.

| Langkah | Isi |
|---|---|
| `preflight` | cek alat, dua database, kunci ES256 project baru, daftar layanan VPS |
| `rehearse` | skema (sekali) + salin data + verify, tanpa downtime |
| `freeze` | hentikan timer lalu layanan yang memakai `/etc/treelogy/env` atau `/etc/treelogy-finance/api.env` |
| `copy` | di VPS: dump Sydney → kosongkan tabel baru → muat dalam satu transaksi (trigger mati) → `analyze` |
| `verify` | di VPS: fingerprint dua sisi, harus IDENTIK |
| `switch` | hanya jika freeze ada dan verify IDENTIK sesudahnya; tulis env Singapura dari file live saat itu, aktifkan, nyalakan lagi, smoke |
| `catchup` | `db:backfill` 7 hari dari semua marketplace ke database baru (aman diulang, kunci channel+id) |
| `rollback` | kembalikan `*.bak-<waktu>-sydney` dan restart — data yang masuk setelah switch tidak ikut |
| `cleanup` | hapus kredensial dan dump di VPS dan laptop |

Hal yang ditemukan dan sudah ditangani di skrip:

- **Salin dari VPS, bukan laptop.** Dari laptop dump Sydney ±30 KB/s dan sempat macet tanpa error;
  dari VPS 25 MB dalam ±30 detik. Koneksi memakai keepalive + `tcp_user_timeout`, dump diulang 3×.
- **Hak akses tabel.** Tabel hasil restore mendapat grant default Supabase ke `anon`/`authenticated`
  yang di project lama sudah dicabut; `pg_dump` tidak menulis "revoke". `table_acl` mencabut semua
  lalu memutar ulang GRANT/REVOKE tabel dari dump. Default privilege fungsi juga disamakan.
- **Token marketplace ada di `/etc/treelogy/env`.** Env Singapura ditulis saat `switch` dari file live,
  bukan berjam-jam sebelumnya, supaya token yang baru diperbarui tidak tertimpa.
- **`/etc/treelogy-finance` tidak bisa dibaca user ssh** — semua cek file di sana lewat `sudo`.
- State omnichannel (ledger Mekari, cache) ada di Redis, bukan Supabase — tidak ikut pindah.

## Sisa pekerjaan

- [ ] Setelah beberapa hari stabil: pause project lama di dashboard (jangan dihapus dulu).
- [ ] Setelah pause: hapus `~/.config/treelogy-finance/migrate-sg.env`, `tokopedia-env.bak-sydney`,
      `backend/.env.bak-sydney`, dan backup `*.bak-*-sydney` di VPS.
- [ ] Project baru, Authentication: aktifkan *Leaked password protection*; pastikan *Allow new users
      to sign up* nonaktif; isi *Site URL* bila nanti memakai email reset password.
- [ ] Bila deployment Vercel `tokopedia-treelogy-dev` masih dipakai: ganti `SUPABASE_*` di env Vercel.
- [ ] Sudah ada sebelum migrasi, tidak terkait: kuota dashboard Mekari habis (`treelogy-sweep` gagal
      sebelum menyapu, webhook Shopee menulis error kuota setelah pesanan tersimpan).
