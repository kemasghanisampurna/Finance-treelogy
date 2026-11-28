-- =============================================================================
-- Treelogy Finance · 07 · Starting data
-- -----------------------------------------------------------------------------
-- A working chart of accounts, the account roles automatic postings rely on,
-- the sales channels as the omnichannel system names them, and the product
-- master with its bundle recipes. Everything here can be edited in the app.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Numbering
-- ---------------------------------------------------------------------------
insert into public.fin_sequences (key, prefix, pad) values
  ('journal',          'JE-',  6),
  ('sales_invoice',    'INV-', 5),
  ('purchase_invoice', 'PI-',  5),
  ('expense',          'EXP-', 5),
  ('receive_money',    'BKM-', 5),
  ('spend_money',      'BKK-', 5),
  ('transfer',         'TRF-', 5),
  ('payment_in',       'RP-',  5),
  ('payment_out',      'PP-',  5),
  ('settlement',       'SET-', 5),
  ('fixed_asset',      'AST-', 4);

-- ---------------------------------------------------------------------------
-- Chart of accounts
-- ---------------------------------------------------------------------------
insert into public.fin_accounts (code, name, category, is_system, description) values
  -- Kas & Bank
  ('1-10001', 'Kas',                                   'cash_bank', false, ''),
  ('1-10002', 'Bank BCA',                              'cash_bank', false, 'Rekening operasional utama'),
  ('1-10003', 'Kas Kecil',                             'cash_bank', false, ''),
  -- Akun Piutang
  ('1-10100', 'Piutang Usaha',                         'accounts_receivable', true,  'Faktur penjualan yang belum dibayar'),
  ('1-10101', 'Piutang Konsinyasi & Grosir',           'accounts_receivable', true,  'Penjualan manual sumber CS dan WS'),
  ('1-10102', 'Piutang Konsumen Umum',                 'accounts_receivable', true,  'Penjualan manual: La Brisa, WhatsApp, walk-in'),
  ('1-10103', 'Piutang Shopee',                        'accounts_receivable', true,  'Dana penjualan yang masih ditahan Shopee'),
  ('1-10104', 'Piutang Tokopedia & TikTok Shop',       'accounts_receivable', true,  'Dana penjualan yang masih ditahan Tokopedia / TikTok Shop'),
  ('1-10105', 'Piutang Website (Payment Gateway)',     'accounts_receivable', true,  'Dana penjualan website yang belum dicairkan payment gateway'),
  -- Persediaan
  ('1-10200', 'Persediaan Barang Jadi',                'inventory', true,  ''),
  ('1-10201', 'Persediaan Bahan Baku & Kemasan',       'inventory', false, ''),
  -- Aktiva Lancar Lainnya
  ('1-10300', 'Piutang Lainnya',                       'other_current_asset', false, ''),
  ('1-10400', 'Uang Muka Pembelian',                   'other_current_asset', false, ''),
  ('1-10401', 'Biaya Dibayar di Muka',                 'other_current_asset', false, ''),
  ('1-10500', 'PPN Masukan',                           'other_current_asset', true,  ''),
  ('1-10501', 'Pajak Dibayar di Muka',                 'other_current_asset', false, ''),
  -- Aktiva Tetap
  ('1-10700', 'Aset Tetap - Bangunan',                 'fixed_asset', false, ''),
  ('1-10701', 'Aset Tetap - Kendaraan',                'fixed_asset', false, ''),
  ('1-10702', 'Aset Tetap - Mesin & Peralatan',        'fixed_asset', false, ''),
  ('1-10703', 'Aset Tetap - Perlengkapan Kantor',      'fixed_asset', false, ''),
  -- Depresiasi & Amortisasi
  ('1-10750', 'Akumulasi Penyusutan - Bangunan',            'accumulated_depreciation', false, ''),
  ('1-10751', 'Akumulasi Penyusutan - Kendaraan',           'accumulated_depreciation', false, ''),
  ('1-10752', 'Akumulasi Penyusutan - Mesin & Peralatan',   'accumulated_depreciation', false, ''),
  ('1-10753', 'Akumulasi Penyusutan - Perlengkapan Kantor', 'accumulated_depreciation', false, ''),
  -- Akun Hutang
  ('2-20100', 'Hutang Usaha',                          'accounts_payable', true,  'Faktur pembelian dan biaya yang belum dibayar'),
  -- Kewajiban Lancar Lainnya
  ('2-20200', 'Hutang Lain-lain',                      'other_current_liability', false, ''),
  ('2-20201', 'Hutang Gaji',                           'other_current_liability', false, ''),
  ('2-20300', 'Pendapatan Diterima di Muka',           'other_current_liability', false, ''),
  ('2-20400', 'Biaya yang Masih Harus Dibayar',        'other_current_liability', false, ''),
  ('2-20500', 'PPN Keluaran',                          'other_current_liability', true,  ''),
  ('2-20501', 'Hutang PPh 21',                         'other_current_liability', false, ''),
  ('2-20502', 'Hutang PPh 23',                         'other_current_liability', false, ''),
  ('2-20503', 'Hutang PPh Final / Badan',              'other_current_liability', false, ''),
  -- Kewajiban Jangka Panjang
  ('2-20700', 'Hutang Bank',                           'long_term_liability', false, ''),
  -- Ekuitas
  ('3-30000', 'Modal Disetor',                         'equity', false, ''),
  ('3-30100', 'Laba Ditahan',                          'equity', true,  ''),
  ('3-30200', 'Prive / Dividen',                       'equity', false, ''),
  ('3-30999', 'Ekuitas Saldo Awal',                    'equity', true,  'Penyeimbang saat saldo awal dimasukkan'),
  -- Pendapatan
  ('4-40000', 'Pendapatan Penjualan',                  'revenue', true,  ''),
  ('4-40100', 'Diskon Penjualan',                      'revenue', false, ''),
  ('4-40200', 'Retur Penjualan',                       'revenue', false, ''),
  -- Harga Pokok Penjualan
  ('5-50000', 'Harga Pokok Penjualan',                 'cogs', true,  ''),
  ('5-50300', 'Pengiriman ke Pelanggan',               'cogs', true,  'Ongkos kirim yang ditagihkan ke pembeli dikreditkan ke sini, biaya ekspedisi didebit ke sini'),
  ('5-50400', 'Penyesuaian Persediaan',                'cogs', true,  'Selisih stok opname dan penyesuaian nilai persediaan'),
  ('5-50500', 'Barang Rusak & Kirim Ulang',            'cogs', true,  'Nilai barang yang dikirim ulang tanpa penjualan'),
  -- Beban
  ('6-60000', 'Iklan & Promosi',                       'expense', false, ''),
  ('6-60001', 'Komisi & Admin Marketplace',            'expense', true,  'Potongan marketplace saat pencairan'),
  ('6-60002', 'Biaya Layanan & Program Marketplace',   'expense', false, 'Gratis ongkir, cashback, program promo marketplace'),
  ('6-60003', 'Biaya Payment Gateway',                 'expense', true,  'Potongan payment gateway website'),
  ('6-60004', 'Voucher & Promo Ditanggung Penjual',    'expense', false, ''),
  ('6-60005', 'Hadiah & Sampel Promosi',               'expense', true,  'Nilai free gift yang ikut dikirim'),
  ('6-60100', 'Gaji & Tunjangan',                      'expense', false, ''),
  ('6-60101', 'BPJS',                                  'expense', false, ''),
  ('6-60200', 'Sewa',                                  'expense', false, ''),
  ('6-60201', 'Listrik, Air & Internet',               'expense', false, ''),
  ('6-60202', 'Perlengkapan Kantor',                   'expense', false, ''),
  ('6-60203', 'Software & Langganan',                  'expense', false, ''),
  ('6-60204', 'Jasa Profesional',                      'expense', false, ''),
  ('6-60205', 'Transportasi & Perjalanan',             'expense', false, ''),
  ('6-60206', 'Pengemasan & Bahan Kemas',              'expense', false, ''),
  ('6-60207', 'Perbaikan & Pemeliharaan',              'expense', false, ''),
  ('6-60208', 'Biaya Bank',                            'expense', true,  ''),
  ('6-60300', 'Beban Penyusutan',                      'expense', true,  ''),
  ('6-60999', 'Beban Lain-lain',                       'expense', false, ''),
  -- Pendapatan Lainnya
  ('7-70000', 'Pendapatan Bunga',                      'other_income', false, ''),
  ('7-70099', 'Pendapatan Lain-lain',                  'other_income', false, ''),
  -- Beban Lainnya
  ('8-80000', 'Beban Bunga',                           'other_expense', false, ''),
  ('8-80100', 'Beban Pajak',                           'other_expense', false, '');

-- ---------------------------------------------------------------------------
-- Account roles for automatic postings
-- ---------------------------------------------------------------------------
insert into public.fin_account_links (key, label, hint, account_id, sort)
select v.key, v.label, v.hint, a.id, v.sort
  from (values
    ('ar',                   'Piutang usaha',               'Faktur penjualan yang belum dibayar',                         '1-10100', 10),
    ('ap',                   'Hutang usaha',                'Faktur pembelian dan biaya yang dibayar nanti',               '2-20100', 20),
    ('sales',                'Pendapatan penjualan',        'Akun pendapatan bawaan untuk produk dan kanal',               '4-40000', 30),
    ('sales_shipping',       'Ongkos kirim ditagihkan',     'Ongkos kirim yang dibayar pembeli (website, penjualan manual)', '5-50300', 40),
    ('cogs',                 'Harga pokok penjualan',       'HPP bawaan saat barang terjual',                              '5-50000', 50),
    ('inventory',            'Persediaan',                  'Akun persediaan bawaan produk',                               '1-10200', 60),
    ('inventory_adjustment', 'Penyesuaian persediaan',      'Lawan jurnal stok opname',                                    '5-50400', 70),
    ('vat_out',              'PPN keluaran',                'Pajak atas penjualan',                                        '2-20500', 80),
    ('vat_in',               'PPN masukan',                 'Pajak atas pembelian',                                        '1-10500', 90),
    ('opening_equity',       'Ekuitas saldo awal',          'Penyeimbang saldo awal',                                      '3-30999', 100),
    ('retained_earnings',    'Laba ditahan',                'Laba tahun-tahun sebelumnya pada neraca',                     '3-30100', 110),
    ('marketplace_fee',      'Potongan marketplace',        'Akun bawaan potongan saat pencairan marketplace',             '6-60001', 120),
    ('gateway_fee',          'Potongan payment gateway',    'Akun bawaan potongan pencairan website',                      '6-60003', 130),
    ('bank_fee',             'Biaya bank',                  'Biaya admin dan transfer bank',                               '6-60208', 140),
    ('depreciation_expense', 'Beban penyusutan',            'Akun bawaan beban penyusutan aset tetap',                     '6-60300', 150)
  ) as v (key, label, hint, code, sort)
  join public.fin_accounts a on a.code = v.code;

-- ---------------------------------------------------------------------------
-- Taxes
-- ---------------------------------------------------------------------------
insert into public.fin_taxes (name, rate, sales_account_id, purchase_account_id)
select v.name, v.rate,
       (select account_id from public.fin_account_links where key = 'vat_out'),
       (select account_id from public.fin_account_links where key = 'vat_in')
  from (values ('PPN 11%', 11), ('PPN 12%', 12)) as v (name, rate);

-- ---------------------------------------------------------------------------
-- Company
-- ---------------------------------------------------------------------------
insert into public.fin_settings (company_name, legal_name, books_start_date)
values ('Treelogy', 'PT Treelogy Regenerative Moringa', date '2026-11-01');

-- ---------------------------------------------------------------------------
-- Sales channels (keys match public.orders.channel / payload.source)
-- ---------------------------------------------------------------------------
insert into public.fin_contacts (name, is_customer, channel, notes)
select v.name, true, v.channel, 'Kontak sistem untuk kanal penjualan'
  from (values
    ('Shopee',                          'shopee'),
    ('Tokopedia',                       'tokopedia'),
    ('TikTok Shop',                     'tiktok_shop'),
    ('Website (Shopify)',               'shopify'),
    ('Pelanggan Konsinyasi',            'manual:CS'),
    ('Pelanggan Grosir',                'manual:WS'),
    ('La Brisa',                        'manual:LB'),
    ('Pelanggan WhatsApp',              'manual:DP'),
    ('Pelanggan Walk-in',               'manual:DW'),
    ('Kirim Ulang',                     'manual:RS'),
    ('Pelanggan Manual Lainnya',        'manual')
  ) as v (name, channel);

insert into public.fin_channels
  (channel, name, order_channel, manual_source, receivable_account_id, revenue_account_id, fee_account_id,
   cogs_account_id, contact_id, earns_revenue, term_days, sort)
select v.channel, v.name, v.order_channel, v.manual_source,
       (select id from public.fin_accounts where code = v.receivable),
       (select account_id from public.fin_account_links where key = 'sales'),
       (select account_id from public.fin_account_links where key = v.fee_link),
       (select id from public.fin_accounts where code = v.cogs),
       (select id from public.fin_contacts where channel = v.channel),
       v.earns_revenue, v.term_days, v.sort
  from (values
    ('shopify',     'Website',      'shopify',     null, '1-10105', 'gateway_fee',     null,      true,  14, 10),
    ('shopee',      'Shopee',       'shopee',      null, '1-10103', 'marketplace_fee', null,      true,  14, 20),
    ('tokopedia',   'Tokopedia',    'tokopedia',   null, '1-10104', 'marketplace_fee', null,      true,  14, 30),
    ('tiktok_shop', 'TikTok Shop',  'tiktok_shop', null, '1-10104', 'marketplace_fee', null,      true,  14, 40),
    ('manual:CS',   'Konsinyasi',   'manual',      'CS', '1-10101', 'bank_fee',        null,      true,  7,  50),
    ('manual:WS',   'Grosir',       'manual',      'WS', '1-10101', 'bank_fee',        null,      true,  7,  60),
    ('manual:LB',   'La Brisa',     'manual',      'LB', '1-10102', 'bank_fee',        null,      true,  7,  70),
    ('manual:DP',   'WhatsApp',     'manual',      'DP', '1-10102', 'bank_fee',        null,      true,  7,  80),
    ('manual:DW',   'Walk-in',      'manual',      'DW', '1-10102', 'bank_fee',        null,      true,  7,  90),
    ('manual:RS',   'Kirim Ulang',  'manual',      'RS', '1-10102', 'bank_fee',        '5-50500', false, 7,  100),
    ('manual',      'Manual Lainnya', 'manual',    '',   '1-10102', 'bank_fee',        null,      true,  7,  110)
  ) as v (channel, name, order_channel, manual_source, receivable, fee_link, cogs, earns_revenue, term_days, sort);

-- ---------------------------------------------------------------------------
-- Products (SKUs as the omnichannel master names them) and bundle recipes
-- ---------------------------------------------------------------------------
insert into public.fin_products (sku, name, kind, track_inventory, cogs_account_id)
select v.sku, v.name, v.kind, v.kind = 'goods',
       case when v.gift then (select id from public.fin_accounts where code = '6-60005') end
  from (values
    ('OMP-45-001',  'Moringa Powder 45 gram',              'goods',  false),
    ('OMP-90-001',  'Moringa Powder 90 gram',              'goods',  false),
    ('OMP-180-001', 'Moringa Powder 180 gram',             'goods',  false),
    ('OMC-90-001',  'Moringa Capsules 90 caps',            'goods',  false),
    ('OMC-180-001', 'Moringa Capsules 180 caps',           'goods',  false),
    ('OMC-270-001', 'Moringa Capsules 270 caps',           'goods',  false),
    ('OMO-30-001',  'Moringa Seed Oil 30 ml',              'goods',  false),
    ('OMO-60-001',  'Moringa Seed Oil 60 ml',              'goods',  false),
    ('Bamboo-Scoop', 'Bamboo Scoop',                       'goods',  false),
    ('Bamboo-Whisk', 'Bamboo Whisk 120 prongs',            'goods',  false),
    ('MRS-001',     'Moringa Ritual Set (tanpa powder)',   'goods',  false),
    ('The-Movement-&-Relief', 'The Movement & Relief',     'goods',  false),
    ('Travel-Pouch', 'Travel Pouch (free gift)',           'goods',  true),
    ('Mystery-Gift', 'Moringa Seed Oil 3 ml (free gift)',  'goods',  true),
    ('Discovery-Pack', 'The Discovery Pack',               'bundle', false),
    ('MRS-002',     'Moringa Ritual Set + Powder 45 gram', 'bundle', false),
    ('MRS-003',     'Moringa Ritual Set + Powder 90 gram', 'bundle', false),
    ('MRS-004',     'Moringa Ritual Set + Powder 180 gram', 'bundle', false),
    ('Inside-Out-Protocol', 'Inside Out Protocol 30 Days (Caps 90 + Oil 30 ml)', 'bundle', false),
    ('Inside-Out-60-Protocol180+30', 'Inside Out Protocol 60 Days (Caps 180 + Oil 30 ml)', 'bundle', false),
    ('The-Inside-&-Out180+30', 'Inside Out Protocol 60 Days (Oil 60 ml + Caps 180)', 'bundle', false)
  ) as v (sku, name, kind, gift);

insert into public.fin_product_components (bundle_id, component_id, qty)
select b.id, c.id, v.qty
  from (values
    ('Discovery-Pack', 'OMP-45-001', 1), ('Discovery-Pack', 'OMO-30-001', 1), ('Discovery-Pack', 'OMC-90-001', 1),
    ('MRS-002', 'MRS-001', 1), ('MRS-002', 'OMP-45-001', 1),
    ('MRS-003', 'MRS-001', 1), ('MRS-003', 'OMP-90-001', 1),
    ('MRS-004', 'MRS-001', 1), ('MRS-004', 'OMP-180-001', 1),
    ('Inside-Out-Protocol', 'OMC-90-001', 1), ('Inside-Out-Protocol', 'OMO-30-001', 1),
    ('Inside-Out-60-Protocol180+30', 'OMC-180-001', 1), ('Inside-Out-60-Protocol180+30', 'OMO-30-001', 1),
    ('The-Inside-&-Out180+30', 'OMO-60-001', 1), ('The-Inside-&-Out180+30', 'OMC-180-001', 1)
  ) as v (bundle, component, qty)
  join public.fin_products b on b.sku = v.bundle
  join public.fin_products c on c.sku = v.component;
