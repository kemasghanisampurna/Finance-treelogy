-- =============================================================================
-- Mekari Jurnal · purchases as Jurnal shows them (read from my.jurnal.id on 2026-11-30)
-- -----------------------------------------------------------------------------
-- Applied once to the live books after migrations 22-24. The ledger is not
-- touched: the purchase invoices' journal entries already carry Jurnal's exact
-- lines; this fills in what Jurnal's invoice pages show besides the accounts.
--   * the 21 products Jurnal had that Finance did not (raw materials, packaging,
--     labels, equipment, 'shipping' and 'bank charge'), with Jurnal's codes where
--     it had them and a readable code where it had none;
--   * vendor e-mail and address;
--   * each invoice's products, quantities, units, prices and tax, term, order
--     no., message and memo, and tags;
--   * the payment method of each purchase payment, and the purchase order's down
--     payment that settled half of invoice 10006.
-- =============================================================================

insert into public.fin_products (sku, name, kind, unit, buy_price, category, min_stock, track_inventory)
values
  ('1736924837905663963', 'Bamboo Scoop (free gift)', 'goods', 'pcs', 0, '', 0, false),
  ('bank-charge', 'bank charge', 'service', 'pcs', 0, '', 0, false),
  ('BIJI-KERNEL-VAKUM-1KG', 'Biji Kernel Vakum 1kg', 'goods', 'kg', 0, '', 0, false),
  ('BOTTLE-CARD-OIL-3ML', 'Bottle Card Sample Oil 3 mL', 'goods', 'pcs', 8100, '', 0, false),
  ('CAPSULE-SHELL', 'Capsule Shell', 'goods', 'pcs', 0, '', 0, false),
  ('The-Inside-&-Out30', 'Inside Out Moringa Protocol - 30 hari', 'goods', 'pcs', 0, '', 0, false),
  ('The-Inside-&-Out60', 'Inside Out Moringa Protocol - 60 hari', 'goods', 'pcs', 0, '', 0, false),
  ('1726', 'Label Capsule 180', 'goods', 'pcs', 2065, '', 0, false),
  ('1727', 'Label Capsule 90', 'goods', 'pcs', 1015, '', 0, false),
  ('1723', 'Label Oil 60 mL', 'goods', 'pcs', 4000, '', 0, false),
  ('LABEL-POWDER-180G', 'Label Powder 180G (OMP180)', 'goods', 'pcs', 4440, 'Packaging', 300, false),
  ('MORINGA-DRIED-LEAVES', 'Moringa Dried Leaves', 'goods', 'g', 67, 'Raw Material', 20000, false),
  ('Oil-3ml', 'Moringa Seed Oil (free gift) - 3 ml', 'goods', 'pcs', 0, '', 0, false),
  ('OMC-180-BUNDLE', 'OMC 180', 'bundle', 'pcs', 0, '', 0, false),
  ('ROUND-TIN-CAN', 'Round Tin can', 'goods', 'pcs', 0, '', 0, false),
  ('shipping', 'shipping', 'service', 'kg', 0, '', 0, false),
  ('SILICON-LID', 'Silicon Lid', 'goods', 'pcs', 1122, 'Packaging', 3000, false),
  ('The-Discovery-Pack', 'The Discovery Pack - listing Shopee', 'goods', 'pcs', 0, '', 0, false),
  ('TIN-CAN-POWDER-180G', 'Tin Can Powder 180G', 'goods', 'pcs', 23523, 'Packaging', 1000, false),
  ('TINPLATE-CAP-OMP', 'Tinplate Cap Embossed (OMP)', 'goods', 'pcs', 1139, 'Packaging', 3000, false),
  ('WATER-PUMP-DRAKOS-4DFS', 'WATER PUMP DRAKOS 4DFS 5/25 + MTR 3HP/220 V', 'goods', 'pcs', 6600000, '', 0, false)
on conflict (sku) do nothing;

update public.fin_contacts set address = 'Jl. Raya Candi Km. 01 No. 40
Sumenep, Madura' where name = 'AGRO DIPA SUMEKAR' and is_supplier;
update public.fin_contacts set email = 'adiyoga@theia.id',
       address = 'Jln. Kapuk Blok F20 no 16E Kawasan Industri Delta Silikon 3 Lippo Cikarang'
 where name = 'Theia Digilab Indonesia- Cikarang' and is_supplier;

-- Invoice headers.
update public.fin_documents d set term_name = x.term, order_no = x.order_no, message = x.message, memo = x.memo,
       reference = x.reference, price_includes_tax = x.incl
  from (values
    ('PUR-171126-001', 'Custom', '', '', '', '', false),
    ('10006', 'Net 14', 'Purchase Order #INV-199/19092026', '', 'INV-466655 BCA 0409797999 PT. DAITO INTERNUSA SUKSES', '', false),
    ('10003', 'Custom', '', '', '', '', false),
    ('10001', 'Custom', '', 'Total : 20.475.000', '', 'Invoice 505897', true),
    ('10005', 'Net 14', 'Purchase Order #10003', '', '', '', false)
  ) as x (doc_no, term, order_no, message, memo, reference, incl)
 where d.doc_type = 'purchase_invoice' and d.doc_no = x.doc_no;

-- Invoice lines: Jurnal's products on the accounts the journal entry already uses.
delete from public.fin_document_lines dl using public.fin_documents d
 where dl.document_id = d.id and d.doc_type = 'purchase_invoice'
   and d.doc_no in ('PUR-171126-001', '10006', '10003', '10001', '10005');

with l (doc_no, line_no, sku, description, qty, unit, unit_price, amount, tax_amount, account_code, tax) as (values
  ('PUR-171126-001', 1, 'BIJI-KERNEL-VAKUM-1KG', '', 150, 'kg', 120000, 18000000, 0, '13.06.01', null),
  ('PUR-171126-001', 2, 'MORINGA-DRIED-LEAVES', '', 200, 'g', 120000, 24000000, 0, '13.06.01', null),
  ('10006', 1, 'BOTTLE-CARD-OIL-3ML', 'CARD OIL 3ML', 1000, 'Pcs', 8100, 8100000, 0, '13.04.09', null),
  ('10003', 1, 'WATER-PUMP-DRAKOS-4DFS', '', 1, 'Pcs', 6600000, 6600000, 0, '15.03.01', null),
  ('10001', 1, '1727', '', 10000, 'Pcs', 1015, 9144144.14, 1005855.86, '51.01.01', 'PPN 11%'),
  ('10001', 2, '1726', '', 5000, 'Pcs', 2065, 9301801.80, 1023198.20, '51.01.01', 'PPN 11%'),
  ('10001', 3, '1723', '', 1000, 'Pcs', 4000, 3603603.60, 396396.39, '51.01.01', 'PPN 11%'),
  ('10005', 1, 'BIJI-KERNEL-VAKUM-1KG', 'Biji Kernel Vakum 1kg', 20, 'kg', 135000, 2700000, 0, '13.06.01', null),
  ('10005', 2, 'shipping', 'Ongkir', 1, 'kg', 165000, 165000, 0, '61.03.05', null)
)
insert into public.fin_document_lines (document_id, line_no, product_id, account_id, description, qty, unit, unit_price, amount, tax_id, tax_amount)
select d.id, l.line_no, p.id, a.id, l.description, l.qty, l.unit, l.unit_price, l.amount, t.id, l.tax_amount
  from l
  join public.fin_documents d on d.doc_type = 'purchase_invoice' and d.doc_no = l.doc_no
  join public.fin_products p on p.sku = l.sku
  join public.fin_accounts a on a.code = l.account_code
  left join public.fin_taxes t on t.name = l.tax;

update public.fin_documents d
   set subtotal = (select sum(amount) from public.fin_document_lines where document_id = d.id),
       tax_total = d.total - (select sum(amount) from public.fin_document_lines where document_id = d.id)
 where d.doc_type = 'purchase_invoice';

insert into public.fin_document_tags (document_id, tag_id)
select d.id, t.id from public.fin_documents d join public.fin_tags t on t.name in ('Seeds', 'Leaves')
 where d.doc_type = 'purchase_invoice' and d.doc_no = 'PUR-171126-001'
on conflict do nothing;

-- Payments: how each was paid, and what it paid, as Jurnal lists them.
update public.fin_payments p set method = x.method, reference = x.reference
  from (values
    ('PP-BCA-11-OUT-00121', 'Bank Transfer', 'Purchase Invoice #PUR-171126-001'),
    ('PP-10002', 'Bank Transfer', 'Purchase Invoice #10006'),
    ('PP-44', 'Cash', 'Purchase Invoice #10003'),
    ('PP-10003', 'Bank Transfer', 'Purchase Invoice #10001'),
    ('PP-10001', 'Cash', 'Purchase Invoice #10005')
  ) as x (pay_no, method, reference)
 where p.pay_no = x.pay_no;

-- The purchase order's down payment (Jurnal "Purchase Order Payment #10004") that
-- settled half of invoice 10006. Its journal entry already exists; this records it
-- as the payment it was, so the invoice shows both halves.
with je as (
  select e.id, e.date from public.fin_journal_entries e where e.source_ref = 'jurnal:Purchase Order Payment:10004'
), pay as (
  insert into public.fin_payments (pay_no, direction, date, contact_id, cash_account_id, amount, reference, memo, journal_entry_id, method)
  select 'PO-10004', 'out', je.date, d.contact_id, (select id from public.fin_accounts where code = '11.02.01'), 4050000,
         'Purchase Order #INV-199/19092026', 'Purchase order down payment', je.id, 'Bank Transfer'
    from je, public.fin_documents d
   where d.doc_type = 'purchase_invoice' and d.doc_no = '10006'
     and not exists (select 1 from public.fin_payments where pay_no = 'PO-10004')
  returning id
)
insert into public.fin_payment_allocations (payment_id, document_id, amount)
select pay.id, d.id, 4050000 from pay, public.fin_documents d where d.doc_type = 'purchase_invoice' and d.doc_no = '10006';
