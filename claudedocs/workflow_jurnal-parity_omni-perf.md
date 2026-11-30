# Workflow: Jurnal parity (Finance) + performa omnichannel

Dibuat 30 Nov 2026 dari observasi langsung my.jurnal.id (read-only, Claude in Chrome) dan pembacaan kode
`Finance-treelogy` serta `tokopedia-treelogy-dev`.

## Observasi Mekari Jurnal (menu yang dipakai Treelogy)

| Menu | Yang dilihat |
|---|---|
| Reports | 8 tab: Business overview (Balance sheet, General ledger, Profit & loss, Journal, Cash flow, Trial balance, Changes in equity, Executive summary) · Sales (Sales list, by customer, Customer balance, Aged receivable, by product, …) · Purchases (Purchase list, by vendor, Vendor balance, Expense list, Expense details, Aged payable, by product) · Products (Inventory summary/valuation/details) · Assets (Fixed asset summary/details, Sold/disposed) · Bank (Reconciliation summary, Bank statement) · Tax (Withholding, Sales tax) |
| Cash & bank | 4 kartu: Piutang 30 hari ke depan · Hutang 30 hari ke depan · Saldo kas & bank · Saldo kartu kredit; daftar rekening; tombol Transfer / Terima / Kirim uang |
| Sales | 3 kartu (Unpaid, Overdue, Payments received 30 hari); kolom Date · Number (+memo) · Customer · Due date · Status · Balance due · Total · **Tags** |
| Purchases | 3 kartu (Unpaid, Overdue, Payments sent 30 hari); kolom sama + **Tags** (Seeds, Leaves) |
| Expenses | 3 kartu (Bulan ini, 30 hari terakhir, Open); kolom Date · Number · **Category** · Beneficiary · Status · Balance due · Total · **Tags** (Farm 1, Farm 2) |
| Contacts | Daftar kontak per jenis, import/export, filter |
| Products | 4 kartu stok (tersedia, menipis, habis, gudang); kolom nama · kode · kategori · stok · min stok · satuan · harga rata2 · harga beli terakhir · beli · jual; tab Stock adjustment |
| Assets | Tab Pending · Active · Sold/Disposed · Depreciation |
| Chart of accounts | Kode · Nama · Kategori · Pajak default · Saldo; toggle akun arsip |
| Other lists | Tag category, Transactions, Period lock, Product categories, Payment methods, Taxes, Units, Terms, Attachments, Recurring, Currency |

## Celah Finance vs Jurnal

Sudah ada: laba rugi, neraca, arus kas, neraca saldo, umur piutang/hutang, penjualan per kanal/produk,
persediaan, PPN, kas & bank + rekonsiliasi, faktur penjualan/pembelian, biaya, kontak, produk + penyesuaian,
aset tetap + penyusutan, daftar akun, jurnal umum, pengaturan pajak & tutup buku.

Belum ada (urut prioritas):
1. Laporan: Buku besar (semua akun), Perubahan ekuitas, Penjualan per pelanggan, Saldo pelanggan,
   Pembelian per supplier, Saldo supplier, Rincian biaya per kategori, Pembelian per produk,
   Rincian mutasi persediaan; halaman laporan dikelompokkan per tab seperti Jurnal.
2. Kartu ringkasan: Kas & bank (4 kartu Jurnal), Biaya (bulan ini / 30 hari / belum dibayar).
3. Kolom "Kategori" (akun beban) di daftar biaya.
4. Daftar lain (/daftar-lain): Transaksi (semua dokumen), Pajak, Tutup buku, Satuan.
5. Aset tetap: tab Aktif · Dilepas · Penyusutan.
6. **Tag** (Farm 1/Farm 2/Website/Seeds/Leaves) di dokumen + filter + laba rugi per tag — butuh migrasi skema.
7. Kategori produk + stok minimum — butuh migrasi skema.

## Fase & urutan

| Fase | Isi | Butuh persetujuan |
|---|---|---|
| P1 | Omnichannel: CSS/JS dari shell ke file statis ber-cache, font self-host, speculation rules prefetch | push ke `main` = auto-deploy → **tanya dulu** |
| P2 | Omnichannel: nginx gzip untuk `api.treelogy-services.my.id` | ubah nginx di VPS → **tanya dulu** |
| P3 | Finance: laporan baru (op SQL inline di `backend/src/ops.rs`, tanpa migrasi) + halaman laporan ber-tab | deploy → tanya dulu |
| P4 | Finance: kartu ringkasan, kolom kategori biaya, daftar lain, tab aset | deploy → tanya dulu |
| P5 | Finance: tag & kategori produk (migrasi + UI) | migrasi DB live → **tanya dulu** |
| P6 | Omnichannel: filter/paginasi di SQL (RPC) | perubahan terbesar & berisiko; dikerjakan setelah P1–P2 terukur |

## Gerbang kualitas

- Finance: `cargo fmt --check && cargo clippy --release -- -D warnings && cargo test`, `npm run test:db`,
  `npx astro check && npx vitest run`, lalu jalankan lokal dengan `scripts/dev-db.mjs` dan buka halaman baru.
- Omnichannel: `npm test`, render halaman dashboard lokal, bandingkan ukuran HTML sebelum/sesudah.
- Tidak ada push, deploy, perubahan nginx, atau migrasi DB live tanpa persetujuan eksplisit.
