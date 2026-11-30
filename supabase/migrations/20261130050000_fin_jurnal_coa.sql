-- =============================================================================
-- Treelogy Finance · 18 · Chart of accounts, account mapping and tags from Mekari Jurnal
-- -----------------------------------------------------------------------------
-- Treelogy keeps its books in Mekari Jurnal today. So that Finance can take over
-- without anyone relearning an account, this brings over, as of 30 Nov 2026:
--
--   * the chart of accounts: all 415 active accounts, same codes, names and
--     categories (supabase/seed/jurnal-coa.tsv, read from my.jurnal.id);
--   * Jurnal's account mapping (Settings → Account Mapping) as the account roles
--     automatic postings use, with the roles Finance does not post yet recorded too;
--   * the omnichannel → Jurnal integration (omnichannel src/mekari/sources.js):
--     Shopee, Tokopedia/TikTok Shop and Website orders are paid into the channel's
--     pooling account (11.00.11/12/13, Cash & bank); consignment and wholesale stay in
--     15.00.01, La Brisa, WhatsApp, walk-in and resends in 15.00.02; payout deductions
--     go to Shopee Fee, Tokopedia Fee and Xendit Fee;
--   * Jurnal's 23 tags, each sales channel carrying the tag Jurnal gives its orders.
--
-- Products sell into the mapped revenue account and, as in Jurnal, carry no account
-- of their own. The previous Finance chart is archived, not deleted; channel sales
-- are booked again into the new accounts by the next sync.
-- =============================================================================

-- Accounts -------------------------------------------------------------------
insert into public.fin_accounts (code, name, category, description, is_active)
values
  ('11.00.11', 'Pooling Account for Shopee', 'cash_bank', '', true),
  ('11.00.12', 'Pooling Account for Tokopedia', 'cash_bank', '', true),
  ('11.00.13', 'Pooling Account for Website', 'cash_bank', '', true),
  ('11.01.01', 'Petty Cash - Sacha', 'cash_bank', '', true),
  ('11.01.02', 'Petty Cash - Farm', 'cash_bank', '', true),
  ('11.01.03', 'Petty Cash - Factory', 'cash_bank', '', true),
  ('11.01.04', 'Petty Cash - Office Cash', 'cash_bank', '', true),
  ('11.01.05', 'Petty Cash - Office Rekening', 'cash_bank', '', true),
  ('11.01.06', 'Petty Cash - La Brisa', 'cash_bank', '', true),
  ('11.01.07', 'Petty Cash Office - Blu', 'cash_bank', '', true),
  ('11.02.01', 'BNI - IDR', 'cash_bank', '', true),
  ('11.02.02', 'BNI - EUR', 'cash_bank', '', true),
  ('11.02.03', 'BNI - USD', 'cash_bank', '', true),
  ('11.02.04', 'BCA', 'cash_bank', '', true),
  ('11.02.05', 'Hana Bank - IDR', 'cash_bank', '', true),
  ('11.02.06', 'Hana Bank - CNY', 'cash_bank', '', true),
  ('11.02.07', 'Paid Advance Purchase', 'cash_bank', '', true),
  ('11.04.01', 'Intercompany Transfer to Airwallex', 'cash_bank', '', true),
  ('11.04.02', 'Intercompany Transfer to PT Local', 'cash_bank', '', true),
  ('11.04.03', 'Intercompany Transfer to BNI/BCA', 'cash_bank', '', true),
  ('12.01.00', 'Account Receivable - General', 'accounts_receivable', '', true),
  ('12.01.01', 'Account Receivable (A/R) - QBO', 'accounts_receivable', '', true),
  ('12.01.07', 'Accounts Receivable (A/R) - Clearing account', 'accounts_receivable', '', true),
  ('12.01.08', 'Unbilled Accounts Receivable', 'accounts_receivable', '', true),
  ('12.02.01', 'Cash Advance', 'accounts_receivable', '', true),
  ('12.02.02', 'Loans of PT. Treelogy Regeneratif Moringa', 'accounts_receivable', '', true),
  ('13.01.01', 'Organic Moringa Capsule 90', 'inventory', '', true),
  ('13.01.02', 'Organic Moringa Capsule 90 Grade B', 'inventory', '', true),
  ('13.01.03', 'Organic Moringa Capsule 180', 'inventory', '', true),
  ('13.01.04', 'Organic Moringa Capsule 180 Grade B', 'inventory', '', true),
  ('13.01.05', 'Organic Moringa Powder 45 gr', 'inventory', '', true),
  ('13.01.06', 'Organic Moringa Powder 90 gr', 'inventory', '', true),
  ('13.01.07', 'Organic Moringa Powder 180 gr', 'inventory', '', true),
  ('13.01.08', 'Organic Moringa Oil 30 mL', 'inventory', '', true),
  ('13.01.09', 'Organic Moringa Oil 60 mL', 'inventory', '', true),
  ('13.02.01', 'Capsule Shell', 'inventory', '', true),
  ('13.03.01', 'Round Tin Box 60x60mm Capsule 90', 'inventory', '', true),
  ('13.03.02', 'Bottom Tin Can OMC 90', 'inventory', '', true),
  ('13.03.03', 'Round Tin Box 73x75mm Capsule 180', 'inventory', '', true),
  ('13.03.04', 'Bottom 73x75mm', 'inventory', '', true),
  ('13.03.05', 'Tin Can Powder 45G', 'inventory', '', true),
  ('13.03.06', 'Tin Can Powder 90G', 'inventory', '', true),
  ('13.03.07', 'Tin Can Powder 180G', 'inventory', '', true),
  ('13.03.08', 'Botol Kaca Amber 3 mL', 'inventory', '', true),
  ('13.03.10', 'Glass Bottle 30mL', 'inventory', '', true),
  ('13.03.11', 'Dropper 30mL', 'inventory', '', true),
  ('13.03.12', 'Glass Bottle 60mL', 'inventory', '', true),
  ('13.03.13', 'Dropper 60mL', 'inventory', '', true),
  ('13.03.14', 'Silicon Lid', 'inventory', '', true),
  ('13.04.01', 'Label Capsule 90', 'inventory', '', true),
  ('13.04.02', 'Label Capsule 180', 'inventory', '', true),
  ('13.04.03', 'Label Powder 45G', 'inventory', '', true),
  ('13.04.04', 'Label Powder 90G', 'inventory', '', true),
  ('13.04.05', 'Label Powder 180G', 'inventory', '', true),
  ('13.04.06', 'Label Oil 30mL', 'inventory', '', true),
  ('13.04.07', 'Label Oil 60mL', 'inventory', '', true),
  ('13.04.08', 'Label DTF Logo Treelogy (untuk botol 3mL)', 'inventory', '', true),
  ('13.04.09', 'Bottle Card Organic Moringa Oil 3 mL', 'inventory', '', true),
  ('13.05.01', 'Mailer Box', 'inventory', '', true),
  ('13.05.02', 'Mailer Box Plain', 'inventory', '', true),
  ('13.05.03', 'Honeycomb', 'inventory', '', true),
  ('13.05.04', 'Jute Rope (Tali Goni)', 'inventory', '', true),
  ('13.05.05', 'Pouch Treelogy', 'inventory', '', true),
  ('13.05.06', 'Pouch Polos', 'inventory', '', true),
  ('13.05.07', 'Paper Bag Small', 'inventory', '', true),
  ('13.05.08', 'Paper Bag Medium', 'inventory', '', true),
  ('13.05.09', 'Paperbag Large', 'inventory', '', true),
  ('13.05.10', 'Magazine Small', 'inventory', '', true),
  ('13.05.11', 'Magazine Large', 'inventory', '', true),
  ('13.05.12', 'Moringa Ritual Set (Box only)', 'inventory', '', true),
  ('13.05.13', 'Bamboo Scoop', 'inventory', '', true),
  ('13.05.14', 'Bamboo Whisk', 'inventory', '', true),
  ('13.05.15', 'Glass Bowl', 'inventory', '', true),
  ('13.06.01', 'Inventory - Moringa Seeds', 'inventory', '', true),
  ('13.06.02', 'Inventory - Dried Leaves', 'inventory', '', true),
  ('14.01.01', 'Prepaid expenses', 'other_current_asset', '', true),
  ('14.01.02', 'Prepaid Operating expenses', 'other_current_asset', '', true),
  ('14.01.03', 'Prepaid Rent (Leasehold Improvements)', 'other_current_asset', '', true),
  ('14.01.04', 'Prepaid Rent - Umalas Office', 'other_current_asset', '', true),
  ('14.01.05', 'Prepaid Insurance - FACTORY', 'other_current_asset', '', true),
  ('14.01.06', 'Prepaid Insurance - FARM', 'other_current_asset', '', true),
  ('14.01.07', 'Prepaid Delivery to Customer', 'other_current_asset', 'Deposit to Lion Parcel vendor - Eko Yeyen Prasetyo', true),
  ('14.01.08', 'Prepaid Shopee Ads', 'other_current_asset', '', true),
  ('14.01.09', 'Prepaid Tokped Ads', 'other_current_asset', '', true),
  ('14.02.01', 'VAT In', 'other_current_asset', '', true),
  ('14.02.02', 'Prepaid Income Tax - PPh 22', 'other_current_asset', '', true),
  ('14.02.03', 'Prepaid Income Tax - PPh 23', 'other_current_asset', '', true),
  ('14.02.04', 'Prepaid Income Tax - PPh 25', 'other_current_asset', '', true),
  ('14.03.01', 'Advances', 'other_current_asset', '', true),
  ('14.03.02', 'Undeposited Funds', 'other_current_asset', '', true),
  ('14.03.03', 'Overbook to PT Local', 'other_current_asset', '', true),
  ('14.03.04', 'Other current assets', 'other_current_asset', '', true),
  ('15.00.01', 'Accounts Receivable - Consignment', 'accounts_receivable', '', true),
  ('15.00.02', 'Accounts Receivable (A/R) - General Consumer', 'accounts_receivable', '', true),
  ('15.00.03', 'Accounts Receivable (A/R) - Shopee', 'accounts_receivable', '', true),
  ('15.00.04', 'Accounts Receivable (A/R) - Tokopedia', 'accounts_receivable', '', true),
  ('15.00.05', 'Accounts Receivable (A/R) - Website', 'accounts_receivable', '', true),
  ('15.01.01', 'Fixed Assets - Land', 'fixed_asset', '', true),
  ('15.01.02', 'Farm Land', 'other_asset', '', true),
  ('15.01.03', 'Factory Land', 'other_asset', '', true),
  ('15.02.01', 'Fixed Assets - Building', 'fixed_asset', '', true),
  ('15.02.02', 'Fixed Assets - Building Improvements', 'fixed_asset', '', true),
  ('15.02.03', 'Big Factory', 'other_asset', '', true),
  ('15.02.04', 'Mini Factory', 'other_asset', '', true),
  ('15.02.05', 'Bumbak Office', 'other_asset', '', true),
  ('15.02.06', 'Farm Building', 'other_asset', '', true),
  ('15.02.07', 'Bamboo House 1', 'other_asset', '', true),
  ('15.02.08', 'Bamboo House Renovation', 'other_asset', '', true),
  ('15.02.09', 'Bamboo House Renovation 2', 'other_asset', '', true),
  ('15.02.10', 'Work Shed', 'other_asset', '', true),
  ('15.02.11', 'FARM Compost House', 'other_asset', '', true),
  ('15.02.12', 'Farm Compost House 2', 'other_asset', '', true),
  ('15.02.13', 'Farm - Goat House', 'other_asset', '', true),
  ('15.02.14', 'Farm Road', 'other_asset', '', true),
  ('15.03.01', 'Fixed Assets - Machinery & Equipment', 'fixed_asset', '', true),
  ('15.03.02', 'Factory Machinery and Equipment', 'other_asset', '', true),
  ('15.03.03', 'FACTORY KWH Electricity', 'other_asset', '', true),
  ('15.03.04', 'Electricity for Full Farm', 'other_asset', '', true),
  ('15.03.05', 'FARM Machinery', 'other_asset', '', true),
  ('15.03.06', 'FARM Equipment', 'other_asset', '', true),
  ('15.03.07', 'FARM - Drill', 'other_asset', '', true),
  ('15.03.08', 'FARM Water System', 'other_asset', '', true),
  ('15.03.09', 'Water System on Farm phase 2', 'other_asset', '', true),
  ('15.04.01', 'Fixed Assets - Office Equipment', 'fixed_asset', '', true),
  ('15.04.02', 'Office Equipment', 'other_asset', '', true),
  ('15.04.03', 'Office Furnitures and Fixtures', 'other_asset', '', true),
  ('15.04.04', 'FACTORY - Furniture and Fixtures', 'other_asset', '', true),
  ('15.05.01', 'Fixed Assets - Vehicles', 'fixed_asset', '', true),
  ('15.05.02', 'Vehicles - Car and Bike', 'other_asset', '', true),
  ('15.05.03', 'Jimmy Truck', 'other_asset', '', true),
  ('15.05.04', 'L300 Mitsubishi Truck', 'other_asset', '', true),
  ('15.05.05', 'Toyota Hillux', 'other_asset', '', true),
  ('15.05.06', 'Yamaha Bike', 'other_asset', '', true),
  ('15.06.01', 'Fixed Assets - Leased Asset', 'fixed_asset', '', true),
  ('15.06.02', 'Asset (not placed in service yet) - PT MOI Project', 'other_asset', '', true),
  ('16.01.01', 'Accumulated depreciation on property, plant and equipment', 'accumulated_depreciation', '', true),
  ('16.01.02', 'Accumulated Depreciation - Building', 'accumulated_depreciation', '', true),
  ('16.01.03', 'Accumulated Depreciation - Building Improvements', 'accumulated_depreciation', '', true),
  ('16.01.04', 'Accumulated depreciation on Big Factory Building', 'accumulated_depreciation', '', true),
  ('16.01.05', 'Accumulated depreciation on Mini Factory Building', 'accumulated_depreciation', '', true),
  ('16.01.06', 'Accumulated depreciation on Bumbak Office Building', 'accumulated_depreciation', '', true),
  ('16.01.07', 'Accumulated depreciation on Farm Building & Road', 'accumulated_depreciation', '', true),
  ('16.01.08', 'Accumulated Depreciation on FARM - Non Permanent Building', 'accumulated_depreciation', '', true),
  ('16.01.09', 'Accumulated depreciation on Bamboo House', 'accumulated_depreciation', '', true),
  ('16.01.10', 'Accumulated depreciation on Farm Compost House', 'accumulated_depreciation', '', true),
  ('16.01.11', 'Accumulated depreciation on Work Shed', 'accumulated_depreciation', '', true),
  ('16.02.01', 'Accumulated Depreciation - Machinery & Equipment', 'accumulated_depreciation', '', true),
  ('16.02.02', 'Accumulated depreciation on Big Factory Equipment', 'accumulated_depreciation', '', true),
  ('16.02.03', 'Accumulated depreciation on Factory Machinery and Equipment', 'accumulated_depreciation', '', true),
  ('16.02.04', 'Accumulated depreciation on Electricity Full Farm', 'accumulated_depreciation', '', true),
  ('16.02.05', 'Accumulated depreciation on Farm Compost Equipment', 'accumulated_depreciation', '', true),
  ('16.02.06', 'Accumulated depreciation on Farm Machinery & Equipment', 'accumulated_depreciation', '', true),
  ('16.02.07', 'Accumulated depreciation on FARM Machinery and Equipment', 'accumulated_depreciation', '', true),
  ('16.02.08', 'Binocular Telescope', 'accumulated_depreciation', '', true),
  ('16.03.01', 'Accumulated Depreciation - Office Equipment', 'accumulated_depreciation', '', true),
  ('16.03.02', 'Accumulated depreciation on Office Furniture, Fixture and Equipment', 'accumulated_depreciation', '', true),
  ('16.03.03', 'Accumulated depreciation on Factory Furniture and Fixture', 'accumulated_depreciation', '', true),
  ('16.04.01', 'Accumulated Depreciation - Vehicles', 'accumulated_depreciation', '', true),
  ('16.04.02', 'Accumulated depreciation on Vehicles', 'accumulated_depreciation', '', true),
  ('16.05.01', 'Accumulated Depreciation - Leased Asset', 'accumulated_depreciation', '', true),
  ('16.05.02', 'Accumulated Amortization', 'accumulated_depreciation', '', true),
  ('17.01.01', 'Biological Asset - Moringa Plants', 'other_asset', '', true),
  ('17.01.02', 'Biological Asset - Moringa Plants - Leaf', 'other_asset', '', true),
  ('17.01.03', 'Biological Asset - Moringa Plants - Seed and Flower', 'other_asset', '', true),
  ('17.01.04', 'Biological Asset - Moringa Plants - Seedling in Bag', 'other_asset', '', true),
  ('17.01.05', 'Farm - Livestock', 'other_asset', '', true),
  ('17.01.06', 'FARM - Compost', 'other_asset', '', true),
  ('17.02.01', 'Intangible Assets', 'fixed_asset', '', true),
  ('17.02.02', 'Intangibles', 'other_asset', '', true),
  ('17.02.03', 'Investments', 'other_asset', '', true),
  ('17.03.01', 'FACTORY - Supplies and materials', 'other_asset', '', true),
  ('17.03.02', 'FACTORY - Water', 'other_asset', '', true),
  ('17.03.03', 'Uncategorised Asset', 'other_asset', '', true),
  ('21.01.00', 'Trade Payable', 'accounts_payable', '', true),
  ('21.01.01', 'Accounts Payable - Local Suppliers', 'accounts_payable', '', true),
  ('21.01.02', 'Accounts Payable - Global Suppliers', 'accounts_payable', '', true),
  ('21.01.03', 'Unbilled Accounts Payable', 'accounts_payable', '', true),
  ('22.01.01', 'VAT Out', 'other_current_liability', '', true),
  ('22.01.02', 'Tax Payable - PPh 21', 'other_current_liability', '', true),
  ('22.01.03', 'Tax Payable - PPh 22', 'other_current_liability', '', true),
  ('22.01.04', 'Tax Payable - PPh 23', 'other_current_liability', '', true),
  ('22.01.05', 'Tax Payable - PPh 25', 'other_current_liability', '', true),
  ('22.01.06', 'Tax Payable - PPh 26', 'other_current_liability', '', true),
  ('22.01.07', 'Tax Payable - PPh 29', 'other_current_liability', '', true),
  ('22.01.08', 'Tax Payable - WHT 4(2)', 'other_current_liability', '', true),
  ('22.01.09', 'Tax payable', 'other_current_liability', '', true),
  ('22.01.10', 'Prepaid Tax - PPN KMS', 'other_current_liability', '', true),
  ('22.01.11', 'Prepaid Taxes', 'other_current_liability', '', true),
  ('22.02.01', 'Accrued Utilities', 'other_current_liability', '', true),
  ('22.02.02', 'Unearned Revenue', 'other_current_liability', '', true),
  ('22.02.03', 'Accrued expenses', 'expense', '', true),
  ('22.03.01', 'Other Current Liabilities', 'other_current_liability', '', true),
  ('22.03.02', 'Withdrawal from TiktokShop/Tokopedia', 'other_current_liability', '', true),
  ('22.03.03', 'Prepaid Long-term Rent Agreements', 'other_current_liability', '', true),
  ('23.01.01', 'Loan from Alexa (Personal)', 'long_term_liability', '', true),
  ('23.01.02', 'Loan from Alexa (via Barakka Pte. Ltd.)', 'long_term_liability', '', true),
  ('23.01.03', 'Loan from Barakka Pte. Ltd.', 'long_term_liability', '', true),
  ('23.01.04', 'Loan from Barakka Pte. Ltd. (via PT. Aguila)', 'long_term_liability', '', true),
  ('23.01.05', 'Loan from PT. Aguila', 'long_term_liability', '', true),
  ('23.01.06', 'Payable to Shareholders', 'long_term_liability', '', true),
  ('23.02.01', 'Jimmy Truck Payable', 'long_term_liability', '', true),
  ('23.02.02', 'Land Payable', 'long_term_liability', '', true),
  ('31.01.00', 'Shareholders'' equity:', 'equity', '', true),
  ('31.01.01', 'Share capital', 'equity', '', true),
  ('31.01.02', 'Paid In Capital', 'equity', '', true),
  ('31.01.03', 'Additional Paid In Capital', 'equity', '', true),
  ('31.01.04', 'Alexa Contributions', 'equity', '', true),
  ('31.01.05', 'Sacha Contributions', 'equity', '', true),
  ('31.02.01', 'Retained Earnings', 'equity', '', true),
  ('31.02.02', 'Net Income', 'equity', '', true),
  ('31.02.03', 'Dividends', 'equity', '', true),
  ('31.02.04', 'Other Comprehensive Income', 'equity', '', true),
  ('31.02.05', 'Opening Balance Equity', 'equity', '', true),
  ('41.01.01', 'Revenues', 'revenue', '', true),
  ('41.01.02', 'Unbilled Revenues', 'revenue', '', true),
  ('41.02.01', 'Sales Discount', 'revenue', '', true),
  ('41.02.02', 'Sales Return', 'revenue', '', true),
  ('51.01.01', 'COGS', 'cogs', '', true),
  ('51.01.02', 'Cost of Production', 'cogs', '', true),
  ('51.01.03', 'Purchases', 'cogs', '', true),
  ('51.01.04', 'Purchase Discounts', 'cogs', '', true),
  ('51.01.05', 'Purchase Return', 'cogs', '', true),
  ('51.01.06', 'Import Charges', 'cogs', '', true),
  ('51.01.07', 'Consumption', 'cogs', '', true),
  ('51.02.01', 'Makloon Fee', 'cogs', '', true),
  ('51.02.02', 'Macloon Fee of PT. Treelogy Regeneratif Moringa', 'cogs', 'Other costs of sales - COS', true),
  ('51.03.01', 'Delivery to Customer', 'cogs', '', true),
  ('51.03.02', 'Xendit Fee', 'cogs', '', true),
  ('51.03.03', 'Shopee Fee', 'cogs', '', true),
  ('51.03.04', 'Tokopedia Fee', 'cogs', '', true),
  ('61.00.00', 'Selling Expenses', 'expense', '', true),
  ('61.01.01', 'Branding & Marketing', 'expense', '', true),
  ('61.01.02', 'Other Types of Expenses-Advertising Expenses', 'expense', '', true),
  ('61.01.03', 'Other Marketing', 'expense', '', true),
  ('61.01.04', 'Channel discount', 'expense', '', true),
  ('61.02.01', 'Commission & Fees', 'expense', '', true),
  ('61.02.02', 'Commissions and fees', 'expense', '', true),
  ('61.02.03', 'EDC Charges', 'expense', '', true),
  ('61.03.01', 'Travelling - Sales', 'expense', '', true),
  ('61.03.02', 'Fuel, Toll and Parking - Sales', 'expense', '', true),
  ('61.03.03', 'Travel expenses - selling expenses', 'expense', '', true),
  ('61.03.04', 'Communication - Sales', 'expense', '', true),
  ('61.03.05', 'Shipping and delivery expense', 'expense', '', true),
  ('61.04.01', 'Other selling expenses', 'expense', '', true),
  ('62.00.00', 'General & Administrative Expenses', 'expense', '', true),
  ('62.01.00', 'Payroll Expenses', 'expense', '', true),
  ('62.01.01', 'Payroll Expenses:Admin/Office - Payroll Expenses', 'expense', '', true),
  ('62.01.02', 'Payroll Expenses:Admin/Office - Daily Worker Expenses', 'expense', '', true),
  ('62.01.03', 'Payroll Expenses:Admin/Office - THR Expenses', 'expense', '', true),
  ('62.01.04', 'Payroll Expenses:FACTORY - Payroll Expenses', 'expense', '', true),
  ('62.01.05', 'Payroll Expenses:FACTORY - Payroll Expenses:Factory - Daily Worker', 'expense', '', true),
  ('62.01.06', 'Payroll Expenses:FARM - THR Expenses', 'expense', '', true),
  ('62.01.07', 'Payroll Expenses:THR', 'expense', '', true),
  ('62.01.10', 'Payroll Expenses:Tax Allowance - PPH 21 Employee/Non-Employee', 'expense', '', true),
  ('62.01.11', 'BPJS Kesehatan', 'expense', '', true),
  ('62.01.12', 'BPJS TK', 'expense', '', true),
  ('62.01.13', 'Management compensation', 'expense', '', true),
  ('62.01.15', 'Meals and Transport', 'expense', '', true),
  ('62.01.16', 'Overtime', 'expense', '', true),
  ('62.01.17', 'Incentive', 'expense', '', true),
  ('62.01.18', 'Severance', 'expense', '', true),
  ('62.01.19', 'Other Benefit and Allowances', 'expense', '', true),
  ('62.01.20', 'Employee Benefit Expense', 'expense', '', true),
  ('62.01.21', 'Training & Developments', 'expense', '', true),
  ('62.01.22', 'Training and Course', 'expense', '', true),
  ('62.01.23', 'Staff amenities', 'expense', '', true),
  ('62.01.24', 'Factory Staff Amenities', 'expense', '', true),
  ('62.01.25', 'FARM - Staff Amenities', 'expense', '', true),
  ('62.01.26', 'Staff Meals and entertainment', 'expense', '', true),
  ('62.02.01', 'Office expenses:Software Subscriptions', 'expense', '', true),
  ('62.02.02', 'Office Expense', 'expense', '', true),
  ('62.02.03', 'OFFICE - Supplies and materials', 'expense', '', true),
  ('62.02.04', 'Supplies and Materials', 'expense', '', true),
  ('62.02.05', 'Stationery & Printing', 'expense', '', true),
  ('62.02.06', 'Office Stationery and Printing', 'expense', '', true),
  ('62.02.07', 'Factory Stationery & Printing', 'expense', '', true),
  ('62.02.08', 'Farm Stationery & Printing', 'expense', '', true),
  ('62.02.09', 'Stamp & Duty', 'expense', '', true),
  ('62.02.10', 'Securities and Cleaning', 'expense', '', true),
  ('62.02.11', 'Service Charge', 'expense', '', true),
  ('62.02.12', 'Meals', 'expense', '', true),
  ('62.02.13', 'Entertainment', 'expense', '', true),
  ('62.02.14', 'Dues & Subscription', 'expense', '', true),
  ('62.02.15', 'Dues and subscriptions', 'expense', '', true),
  ('62.03.01', 'Utilities Expense', 'expense', '', true),
  ('62.03.02', 'Office Electricity', 'expense', '', true),
  ('62.03.03', 'Electricity - Factory', 'expense', '', true),
  ('62.03.04', 'Electricity - Farm 1', 'expense', '', true),
  ('62.03.05', 'Electricity - Farm 2', 'expense', '', true),
  ('62.03.06', 'Water', 'expense', '', true),
  ('62.03.07', 'Water of Office', 'expense', '', true),
  ('62.03.08', 'PDAM/Water bills', 'expense', '', true),
  ('62.03.09', 'Communication - General', 'expense', '', true),
  ('62.03.10', 'Phone', 'expense', '', true),
  ('62.03.11', 'Office Internet', 'expense', '', true),
  ('62.03.12', 'Factory Internet', 'expense', '', true),
  ('62.03.13', 'Farm Internet', 'expense', '', true),
  ('62.04.01', 'Rent Expenses', 'expense', '', true),
  ('62.04.02', 'Rental Expense - Building', 'expense', '', true),
  ('62.04.03', 'Rental Expense - Vehicle', 'expense', '', true),
  ('62.04.04', 'Rental Expense - Operating Lease', 'expense', '', true),
  ('62.04.05', 'Rental Expense - Others', 'expense', '', true),
  ('62.04.06', 'Equipment rental', 'expense', '', true),
  ('62.04.07', 'Repairs and Maintenance', 'expense', '', true),
  ('62.04.08', 'Petrol', 'expense', '', true),
  ('62.04.09', 'Fuel, Toll and Parking - General', 'expense', '', true),
  ('62.04.10', 'Travelling - General', 'expense', '', true),
  ('62.04.11', 'Transportation & Travel expenses - general and admin expenses', 'expense', '', true),
  ('62.05.01', 'Legal & Professional Fees', 'expense', '', true),
  ('62.05.03', 'Licences', 'expense', '', true),
  ('62.05.04', 'Visa & Permits', 'expense', '', true),
  ('62.05.05', 'Taxes and Licenses', 'expense', '', true),
  ('62.05.06', 'Tax PPN', 'expense', '', true),
  ('62.05.07', 'Penalties', 'expense', '', true),
  ('62.06.01', 'Insurance', 'expense', '', true),
  ('62.06.02', 'Insurance - Disability', 'expense', '', true),
  ('62.06.03', 'Insurance - General', 'expense', '', true),
  ('62.06.04', 'Insurance - Liability', 'expense', '', true),
  ('62.07.01', 'Bank charges', 'expense', '', true),
  ('62.07.02', 'Donations', 'expense', '', true),
  ('62.07.03', 'Donation', 'expense', '', true),
  ('62.07.04', 'R&D Expenses', 'expense', '', true),
  ('62.07.05', 'Bad Debt Expense', 'expense', '', true),
  ('62.07.06', 'Bad debts', 'expense', '', true),
  ('62.07.07', 'Waste Goods Expense', 'expense', '', true),
  ('62.07.08', 'Other general and administrative expenses', 'expense', '', true),
  ('62.07.09', 'Lorot fees', 'expense', '', true),
  ('62.07.10', 'Unapplied Cash Bill Payment Expense', 'expense', '', true),
  ('62.07.11', 'Uncategorised Expense', 'expense', '', true),
  ('63.00.10', 'Office expenses', 'expense', '', true),
  ('63.01.01', 'FARM - Payroll Expenses', 'expense', '', true),
  ('63.01.02', 'Farm - Daily Worker', 'expense', '', true),
  ('63.01.03', 'FARM Staff - short contract', 'expense', '', true),
  ('63.01.04', 'FARM - Supplies and materials', 'expense', '', true),
  ('63.01.05', 'FARM - Pest Control', 'expense', '', true),
  ('63.01.06', 'FARM - R&D Expenses', 'expense', '', true),
  ('63.01.07', 'FARM Electricity', 'expense', '', true),
  ('63.01.08', 'FARM - Water', 'expense', '', true),
  ('63.02.01', 'Factory supplies', 'expense', '', true),
  ('64.01.01', 'Depreciation - Building', 'expense', '', true),
  ('64.01.02', 'Depreciation - Building Improvements', 'expense', '', true),
  ('64.01.03', 'Depreciation - Vehicle', 'expense', '', true),
  ('64.01.04', 'Depreciation - Machinery & Equipment', 'expense', '', true),
  ('64.01.05', 'Depreciation - Office Equipment', 'expense', '', true),
  ('64.01.06', 'Depreciation - Leased Asset', 'expense', '', true),
  ('64.02.01', 'Depreciation: Big factory', 'expense', '', true),
  ('64.02.02', 'Depreciation: Mini Factory', 'expense', '', true),
  ('64.02.03', 'Depreciation:Mini Factory Building', 'expense', '', true),
  ('64.02.04', 'Depreciation: Office Bumbak', 'expense', '', true),
  ('64.02.05', 'Depreciation:Bamboo House 1', 'expense', '', true),
  ('64.02.06', 'Depreciation:Bamboo House Renovation', 'expense', '', true),
  ('64.02.07', 'Depreciation: Bamboo House Renovation 2', 'expense', '', true),
  ('64.02.08', 'Depreciation: FARM - Non Permanent Building', 'expense', '', true),
  ('64.02.09', 'Depreciation:Farm Compost House', 'expense', '', true),
  ('64.02.10', 'Depreciation:Farm Compost House 2', 'expense', '', true),
  ('64.02.11', 'Depreciation: Farm Goat House', 'expense', '', true),
  ('64.02.12', 'Depreciation: Farm Road', 'expense', '', true),
  ('64.02.13', 'Depreciation:Farm Work Shed', 'expense', '', true),
  ('64.02.14', 'Depreciation:Work Shed', 'expense', '', true),
  ('64.03.01', 'Depreciation: Factory Machinery and Equipment', 'expense', '', true),
  ('64.03.02', 'Depreciation:Factory KWH Elecricity', 'expense', '', true),
  ('64.03.03', 'Depreciation:Electricity Full Farm', 'expense', '', true),
  ('64.03.04', 'Depreciation: Farm Compost Machinery', 'expense', '', true),
  ('64.03.05', 'Depreciation:Farm Compost Machinery', 'expense', '', true),
  ('64.03.06', 'Depreciation: Farm Equipment', 'expense', '', true),
  ('64.03.07', 'Depreciation: FARM Machinery', 'expense', '', true),
  ('64.03.08', 'Depreciation:Farm Machinery & Equipment', 'expense', '', true),
  ('64.03.09', 'Depreciation:Water System on Farm', 'expense', '', true),
  ('64.03.10', 'Depreciation:Binocular Telescope', 'expense', '', true),
  ('64.03.11', 'Depreciation:Temprature Meter', 'expense', '', true),
  ('64.03.12', 'Depreciation:Weather Temprature', 'expense', '', true),
  ('64.04.01', 'Depreciation:AC in Office Bumbak', 'expense', '', true),
  ('64.04.02', 'Depreciation:Office Bumbak Equipment', 'expense', '', true),
  ('64.04.03', 'Depreciation:Meja Jati Bumbak', 'expense', '', true),
  ('64.04.04', 'Depreciation: Factory Furniture and Fixture', 'expense', '', true),
  ('64.04.05', 'Depreciation: Office Furniture, Fixture and Equipment', 'expense', '', true),
  ('64.05.01', 'Depreciation: Vehicles - Car and Bike', 'expense', '', true),
  ('64.05.02', 'Depreciation:Jimmy', 'expense', '', true),
  ('64.05.03', 'Depreciation:L300', 'expense', '', true),
  ('64.05.04', 'Depreciation:Toyota Hillux', 'expense', '', true),
  ('64.05.05', 'Depreciation:Yamaha Bike', 'expense', '', true),
  ('71.01.01', 'Interest Income - Bank', 'other_income', '', true),
  ('71.01.02', 'Interest Income - Time deposit', 'other_income', '', true),
  ('71.01.03', 'Interest income', 'other_income', '', true),
  ('71.02.01', 'Commission Income from Consignor', 'other_income', '', true),
  ('71.02.02', 'Gain on Sold Asset', 'other_income', '', true),
  ('71.02.03', 'Other Income', 'other_income', '', true),
  ('71.02.04', 'Other Income (Shipping)', 'other_income', 'Shipping cost paid by customers', true),
  ('71.02.05', 'Other operating income (expenses)', 'other_income', '', true),
  ('71.02.06', 'Rounding', 'other_income', '', true),
  ('8-80003', 'Bank Revaluation', 'other_expense', '', true),
  ('81.01.01', 'Interest Expense', 'other_expense', '', true),
  ('81.01.02', 'Gain/Loss on Forex', 'other_expense', '', true),
  ('81.01.03', 'Foreign Exchange (Profit)/ Loss - Unrealised', 'other_expense', '', true),
  ('81.01.04', 'Foreign Exchange (Profit)/Loss - Realised', 'other_expense', '', true),
  ('81.02.01', '(Gain)/Loss on Disposal of Fixed Assets', 'other_expense', '', true),
  ('81.02.02', 'Loss on disposal of assets', 'other_expense', '', true),
  ('81.02.03', 'Gain/Loss on Asset', 'other_expense', '', true),
  ('81.02.04', 'Inventory Adjustments', 'other_expense', '', true),
  ('81.02.05', 'Provision', 'other_expense', '', true),
  ('81.03.00', 'Other Expense', 'other_expense', '', true),
  ('81.03.01', 'Other Expense:Ceremony/Offerings', 'other_expense', '', true),
  ('81.03.02', 'Reconciliation Discrepancies', 'other_expense', '', true),
  ('81.03.03', 'Loss on discontinued operations, net of tax', 'other_expense', '', true),
  ('81.03.04', 'Other Tax Expense - Penalty, tax interest, Vehicle tax, etc', 'other_expense', '', true),
  ('81.03.05', 'Owner Payable to Company', 'other_expense', '', true),
  ('81.03.06', 'Miscellaneous Expense', 'other_expense', '', true),
  ('91.01.00', 'Income tax expense', 'other_expense', '', true),
  ('91.01.01', 'Income Taxes - Current', 'other_expense', '', true),
  ('91.01.02', 'Income Taxes - Deferred', 'other_expense', '', true),
  ('91.01.03', 'Income tax expense:Tax Expense - PPh 21', 'other_expense', '', true),
  ('91.01.04', 'Income tax expense:Tax Expense - PPh 23', 'other_expense', '', true),
  ('91.01.05', 'Income tax expense:Tax Expense - PPH 26', 'other_expense', '', true),
  ('91.01.06', 'Income tax expense:Tax Expense - PPh 4(2)', 'other_expense', '', true),
  ('91.01.07', 'Income tax expense:Tax Expense - PPH 22', 'other_expense', '', true)
on conflict (code) do update
   set name = excluded.name, category = excluded.category, description = excluded.description,
       is_active = true, updated_at = now();

-- Account mapping --------------------------------------------------------------
insert into public.fin_account_links (key, label, hint, account_id, sort)
select v.key, v.label, v.hint, a.id, v.sort
  from (values
    ('sales', 'Sales revenue', 'Sales: default income account for products and channels', '41.01.01', 30),
    ('sales_discount', 'Sales discount', 'Sales: discounts given on invoices', '41.02.01', 31),
    ('sales_return', 'Sales return', 'Sales: goods returned by customers', '41.02.02', 32),
    ('sales_shipping', 'Sales shipping', 'Sales: shipping paid by the buyer', '71.02.04', 40),
    ('unearned_revenue', 'Unearned revenue', 'Sales: payments received before delivery', '22.02.02', 41),
    ('unbilled_sales', 'Unbilled sales', 'Sales: delivered but not yet invoiced', '41.01.02', 42),
    ('unbilled_receivable', 'Unbilled receivable', 'Sales: receivable for unbilled sales', '12.01.08', 43),
    ('vat_out', 'Sales tax payable', 'Sales: output VAT', '22.01.01', 80),
    ('cogs', 'Purchase (COGS)', 'Purchase: cost of goods sold', '51.01.01', 50),
    ('purchase_shipping', 'Purchase shipping', 'Purchase: shipping on purchases', '51.03.01', 51),
    ('prepayment', 'Prepayment', 'Purchase: down payments to vendors', '14.01.01', 52),
    ('unbilled_payable', 'Unbilled payable', 'Purchase: received but not yet billed', '21.01.03', 53),
    ('vat_in', 'Purchase tax receivable', 'Purchase: input VAT', '14.02.01', 90),
    ('ar', 'Account receivable', 'AR/AP: unpaid sales invoices', '12.01.00', 10),
    ('ap', 'Account payable', 'AR/AP: purchase invoices and expenses paid later', '21.01.00', 20),
    ('inventory', 'Inventory', 'Inventory: default inventory account for products', '13.06.01', 60),
    ('inventory_adjustment', 'Inventory general', 'Inventory: offset account for stock adjustments', '81.02.04', 70),
    ('inventory_waste', 'Inventory waste', 'Inventory: goods written off', '62.07.07', 71),
    ('inventory_production', 'Inventory production', 'Inventory: cost of production', '51.01.02', 72),
    ('opening_equity', 'Opening balance equity', 'Others: offset for opening balances', '31.02.05', 100),
    ('fixed_asset', 'Fixed asset', 'Others: default fixed asset account', '15.04.01', 101),
    ('retained_earnings', 'Retained earnings', 'Others: profits of prior years', '31.02.01', 110),
    ('bank_revaluation', 'Bank revaluation', 'Multi-currency: revaluation of foreign-currency banks', '8-80003', 160),
    ('fx_realised', 'Realised gain/loss', 'Multi-currency: realised exchange difference', '81.01.04', 161),
    ('fx_unrealised', 'Unrealised gain/loss', 'Multi-currency: unrealised exchange difference', '81.01.03', 162),
    ('marketplace_fee', 'Marketplace fees', 'Payouts: default deduction account for marketplaces', '51.03.03', 120),
    ('gateway_fee', 'Payment gateway fees', 'Payouts: deductions on website payouts (Xendit)', '51.03.02', 130),
    ('bank_fee', 'Bank charges', 'Payouts: bank admin and transfer fees', '62.07.01', 140),
    ('depreciation_expense', 'Depreciation expense', 'Fixed assets: default depreciation expense', '64.01.05', 150)
  ) as v (key, label, hint, code, sort)
  join public.fin_accounts a on a.code = v.code
on conflict (key) do update
   set label = excluded.label, hint = excluded.hint, account_id = excluded.account_id, sort = excluded.sort;

-- Taxes post VAT where Jurnal does.
update public.fin_taxes
   set sales_account_id = (select id from public.fin_accounts where code = '22.01.01'),
       purchase_account_id = (select id from public.fin_accounts where code = '14.02.01');

-- Tags --------------------------------------------------------------------------
insert into public.fin_tags (name)
select v.name from (values ('capsule shell'), ('Consignment'), ('Factory'), ('Farm'), ('Farm 1'), ('Farm 2'), ('Kirim ulang'), ('La Brisa'), ('Leaves'), ('Livestock'), ('Mailer Box'), ('Meta Ads'), ('Office'), ('purchasing'), ('Sales'), ('Seeds'), ('Shopee'), ('Tokopedia'), ('WA Order'), ('Walk in'), ('Website'), ('Whatsapp'), ('Wholesale')) as v (name)
 where not exists (select 1 from public.fin_tags t where lower(t.name) = lower(v.name));

-- A channel's orders carry its tag, as Jurnal tags each channel's invoices.
alter table public.fin_channels add column tag_id uuid references public.fin_tags (id) on delete set null;

-- Sales channels ------------------------------------------------------------------
update public.fin_channels c
   set receivable_account_id = r.id,
       revenue_account_id = (select id from public.fin_accounts where code = '41.01.01'),
       fee_account_id = f.id,
       cogs_account_id = null,
       tag_id = (select t.id from public.fin_tags t where lower(t.name) = lower(v.tag))
  from (values
    ('shopee', '11.00.11', '51.03.03', 'Shopee'),
    ('tokopedia', '11.00.12', '51.03.04', 'Tokopedia'),
    ('tiktok_shop', '11.00.12', '51.03.04', 'Tokopedia'),
    ('shopify', '11.00.13', '51.03.02', 'Website'),
    ('manual:CS', '15.00.01', '62.07.01', 'Consignment'),
    ('manual:WS', '15.00.01', '62.07.01', 'Wholesale'),
    ('manual:LB', '15.00.02', '62.07.01', 'La Brisa'),
    ('manual:DP', '15.00.02', '62.07.01', 'Whatsapp'),
    ('manual:DW', '15.00.02', '62.07.01', 'Walk in'),
    ('manual:RS', '15.00.02', '62.07.01', 'Kirim ulang'),
    ('manual', '15.00.02', '62.07.01', null)
  ) as v (channel, receivable, fee, tag)
  join public.fin_accounts r on r.code = v.receivable
  join public.fin_accounts f on f.code = v.fee
 where c.channel = v.channel;

-- Products: no account of their own, as in Jurnal (the mapping above decides).
update public.fin_products set sales_account_id = null, cogs_account_id = null, inventory_account_id = null;

-- Accounts automatic postings rely on are system accounts; the old chart is archived.
update public.fin_accounts a
   set is_system = exists (select 1 from public.fin_account_links k where k.account_id = a.id)
                or exists (select 1 from public.fin_channels c
                            where a.id in (c.receivable_account_id, c.revenue_account_id, c.fee_account_id))
                or exists (select 1 from public.fin_taxes t where a.id in (t.sales_account_id, t.purchase_account_id)),
       is_active = a.code in ('11.00.11', '11.00.12', '11.00.13', '11.01.01', '11.01.02', '11.01.03', '11.01.04', '11.01.05', '11.01.06', '11.01.07', '11.02.01', '11.02.02', '11.02.03', '11.02.04', '11.02.05', '11.02.06', '11.02.07', '11.04.01', '11.04.02', '11.04.03', '12.01.00', '12.01.01', '12.01.07', '12.01.08', '12.02.01', '12.02.02', '13.01.01', '13.01.02', '13.01.03', '13.01.04', '13.01.05', '13.01.06', '13.01.07', '13.01.08', '13.01.09', '13.02.01', '13.03.01', '13.03.02', '13.03.03', '13.03.04', '13.03.05', '13.03.06', '13.03.07', '13.03.08', '13.03.10', '13.03.11', '13.03.12', '13.03.13', '13.03.14', '13.04.01', '13.04.02', '13.04.03', '13.04.04', '13.04.05', '13.04.06', '13.04.07', '13.04.08', '13.04.09', '13.05.01', '13.05.02', '13.05.03', '13.05.04', '13.05.05', '13.05.06', '13.05.07', '13.05.08', '13.05.09', '13.05.10', '13.05.11', '13.05.12', '13.05.13', '13.05.14', '13.05.15', '13.06.01', '13.06.02', '14.01.01', '14.01.02', '14.01.03', '14.01.04', '14.01.05', '14.01.06', '14.01.07', '14.01.08', '14.01.09', '14.02.01', '14.02.02', '14.02.03', '14.02.04', '14.03.01', '14.03.02', '14.03.03', '14.03.04', '15.00.01', '15.00.02', '15.00.03', '15.00.04', '15.00.05', '15.01.01', '15.01.02', '15.01.03', '15.02.01', '15.02.02', '15.02.03', '15.02.04', '15.02.05', '15.02.06', '15.02.07', '15.02.08', '15.02.09', '15.02.10', '15.02.11', '15.02.12', '15.02.13', '15.02.14', '15.03.01', '15.03.02', '15.03.03', '15.03.04', '15.03.05', '15.03.06', '15.03.07', '15.03.08', '15.03.09', '15.04.01', '15.04.02', '15.04.03', '15.04.04', '15.05.01', '15.05.02', '15.05.03', '15.05.04', '15.05.05', '15.05.06', '15.06.01', '15.06.02', '16.01.01', '16.01.02', '16.01.03', '16.01.04', '16.01.05', '16.01.06', '16.01.07', '16.01.08', '16.01.09', '16.01.10', '16.01.11', '16.02.01', '16.02.02', '16.02.03', '16.02.04', '16.02.05', '16.02.06', '16.02.07', '16.02.08', '16.03.01', '16.03.02', '16.03.03', '16.04.01', '16.04.02', '16.05.01', '16.05.02', '17.01.01', '17.01.02', '17.01.03', '17.01.04', '17.01.05', '17.01.06', '17.02.01', '17.02.02', '17.02.03', '17.03.01', '17.03.02', '17.03.03', '21.01.00', '21.01.01', '21.01.02', '21.01.03', '22.01.01', '22.01.02', '22.01.03', '22.01.04', '22.01.05', '22.01.06', '22.01.07', '22.01.08', '22.01.09', '22.01.10', '22.01.11', '22.02.01', '22.02.02', '22.02.03', '22.03.01', '22.03.02', '22.03.03', '23.01.01', '23.01.02', '23.01.03', '23.01.04', '23.01.05', '23.01.06', '23.02.01', '23.02.02', '31.01.00', '31.01.01', '31.01.02', '31.01.03', '31.01.04', '31.01.05', '31.02.01', '31.02.02', '31.02.03', '31.02.04', '31.02.05', '41.01.01', '41.01.02', '41.02.01', '41.02.02', '51.01.01', '51.01.02', '51.01.03', '51.01.04', '51.01.05', '51.01.06', '51.01.07', '51.02.01', '51.02.02', '51.03.01', '51.03.02', '51.03.03', '51.03.04', '61.00.00', '61.01.01', '61.01.02', '61.01.03', '61.01.04', '61.02.01', '61.02.02', '61.02.03', '61.03.01', '61.03.02', '61.03.03', '61.03.04', '61.03.05', '61.04.01', '62.00.00', '62.01.00', '62.01.01', '62.01.02', '62.01.03', '62.01.04', '62.01.05', '62.01.06', '62.01.07', '62.01.10', '62.01.11', '62.01.12', '62.01.13', '62.01.15', '62.01.16', '62.01.17', '62.01.18', '62.01.19', '62.01.20', '62.01.21', '62.01.22', '62.01.23', '62.01.24', '62.01.25', '62.01.26', '62.02.01', '62.02.02', '62.02.03', '62.02.04', '62.02.05', '62.02.06', '62.02.07', '62.02.08', '62.02.09', '62.02.10', '62.02.11', '62.02.12', '62.02.13', '62.02.14', '62.02.15', '62.03.01', '62.03.02', '62.03.03', '62.03.04', '62.03.05', '62.03.06', '62.03.07', '62.03.08', '62.03.09', '62.03.10', '62.03.11', '62.03.12', '62.03.13', '62.04.01', '62.04.02', '62.04.03', '62.04.04', '62.04.05', '62.04.06', '62.04.07', '62.04.08', '62.04.09', '62.04.10', '62.04.11', '62.05.01', '62.05.03', '62.05.04', '62.05.05', '62.05.06', '62.05.07', '62.06.01', '62.06.02', '62.06.03', '62.06.04', '62.07.01', '62.07.02', '62.07.03', '62.07.04', '62.07.05', '62.07.06', '62.07.07', '62.07.08', '62.07.09', '62.07.10', '62.07.11', '63.00.10', '63.01.01', '63.01.02', '63.01.03', '63.01.04', '63.01.05', '63.01.06', '63.01.07', '63.01.08', '63.02.01', '64.01.01', '64.01.02', '64.01.03', '64.01.04', '64.01.05', '64.01.06', '64.02.01', '64.02.02', '64.02.03', '64.02.04', '64.02.05', '64.02.06', '64.02.07', '64.02.08', '64.02.09', '64.02.10', '64.02.11', '64.02.12', '64.02.13', '64.02.14', '64.03.01', '64.03.02', '64.03.03', '64.03.04', '64.03.05', '64.03.06', '64.03.07', '64.03.08', '64.03.09', '64.03.10', '64.03.11', '64.03.12', '64.04.01', '64.04.02', '64.04.03', '64.04.04', '64.04.05', '64.05.01', '64.05.02', '64.05.03', '64.05.04', '64.05.05', '71.01.01', '71.01.02', '71.01.03', '71.02.01', '71.02.02', '71.02.03', '71.02.04', '71.02.05', '71.02.06', '8-80003', '81.01.01', '81.01.02', '81.01.03', '81.01.04', '81.02.01', '81.02.02', '81.02.03', '81.02.04', '81.02.05', '81.03.00', '81.03.01', '81.03.02', '81.03.03', '81.03.04', '81.03.05', '81.03.06', '91.01.00', '91.01.01', '91.01.02', '91.01.03', '91.01.04', '91.01.05', '91.01.06', '91.01.07'),
       updated_at = now();

-- Every channel order is booked again into the new accounts by the next sync run.
delete from public.fin_state where key = 'channel_sync';

-- Open items -------------------------------------------------------------------
-- An order paid into a pooling account is cash the marketplace holds, not a
-- receivable (in Jurnal those invoices are paid and the A/R account stays at zero).
-- Only channels whose receivable is an A/R account leave open items.
CREATE OR REPLACE FUNCTION public.fin__open_items(p_kind text, p_as_of date)
 RETURNS TABLE(contact_id uuid, contact_name text, source text, ref_id text, ref_no text, label text, date date, due_date date, total numeric, balance numeric, days_overdue integer)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select x.contact_id, coalesce(ct.name, '(No contact)'), x.source, x.ref_id, x.ref_no, x.label,
         x.date, x.due_date, x.total, x.balance, greatest(p_as_of - x.due_date, 0)
    from (
      select d.contact_id, 'document' as source, d.id::text as ref_id, d.doc_no as ref_no,
             public.fin__doc_label(d.doc_type) as label,
             d.date, coalesce(d.due_date, d.date) as due_date, d.total,
             d.total - coalesce((
               select sum(pa.amount)
                 from public.fin_payment_allocations pa
                 join public.fin_payments pm on pm.id = pa.payment_id
                where pa.document_id = d.id and pm.status = 'posted' and pm.date <= p_as_of), 0) as balance
        from public.fin_documents d
       where d.status <> 'void' and d.date <= p_as_of and d.cash_account_id is null
         and case when p_kind = 'receivable' then d.doc_type = 'sales_invoice'
                  else d.doc_type in ('purchase_invoice', 'expense') end
      union all
      select op.contact_id, 'channel', op.channel || ':' || op.order_id, op.order_id, c.name,
             op.posted_date, op.posted_date + c.term_days, op.gross, op.gross
        from public.fin_order_postings op
        join public.fin_channels c on c.channel = op.channel_key
        join public.fin_accounts ra on ra.id = c.receivable_account_id and ra.category = 'accounts_receivable'
        left join public.fin_settlements st on st.id = op.settlement_id and st.status = 'posted'
       where p_kind = 'receivable'
         and op.state = 'posted' and op.gross > 0 and op.posted_date <= p_as_of
         and (st.id is null or st.date > p_as_of)
    ) x
    left join public.fin_contacts ct on ct.id = x.contact_id
   where x.balance > 0
$function$;

-- Sales list: an order carries its channel's tag, and the tag filter finds it.
CREATE OR REPLACE FUNCTION public.fin_sales_invoices(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_status  text := coalesce(nullif(public.fin__text(p, 'status'), ''), '');
  v_q       text := nullif(lower(btrim(public.fin__text(p, 'q'))), '');
  v_tag     uuid := public.fin__uuid(p, 'tag_id');
  v_channel text := nullif(public.fin__text(p, 'channel'), '');
  v_limit   integer := least(greatest(coalesce(nullif(public.fin__text(p, 'limit'), '')::integer, 50), 1), 500);
  v_offset  integer := greatest(coalesce(nullif(public.fin__text(p, 'offset'), '')::integer, 0), 0);
  v_today   date := (now() at time zone 'Asia/Jakarta')::date;
  v_result  jsonb;
begin
  if not (public.fin__is_system() or public.fin_is_member()) then
    raise exception 'Access denied.' using errcode = '42501';
  end if;

  with docs as (
    select 'invoice'::text as kind, d.id::text as id, d.doc_no as number,
           nullif(coalesce(nullif(d.reference, ''), d.memo), '') as ref,
           d.date, d.due_date, c.name as customer, d.status, d.balance_due, d.total, d.created_at,
           coalesce((select array_agg(t.name order by lower(t.name))
                       from public.fin_document_tags dt join public.fin_tags t on t.id = dt.tag_id
                      where dt.document_id = d.id), '{}') as tags,
           null::text as channel
      from public.fin_documents d
      left join public.fin_contacts c on c.id = d.contact_id
     where d.doc_type = 'sales_invoice'
       and v_channel is null
       and (v_tag is null or exists (select 1 from public.fin_document_tags dt where dt.document_id = d.id and dt.tag_id = v_tag))
       and (v_q is null or lower(d.doc_no) like '%' || v_q || '%' or lower(d.reference) like '%' || v_q || '%'
            or lower(d.memo) like '%' || v_q || '%' or lower(coalesce(c.name, '')) like '%' || v_q || '%')
  ),
  orders as (
    select 'order'::text as kind, op.channel || ':' || op.order_id as id, op.order_id as number,
           ch.name as ref, op.order_date as date, op.order_date + ch.term_days as due_date,
           coalesce(nullif(o.payload ->> 'customer', ''), nullif(o.buyer, ''), ch.name) as customer,
           case when op.state = 'reversed' then 'void' else 'paid' end as status,
           0::numeric as balance_due, op.gross as total, o.created_at,
           array[coalesce(tg.name, ch.name)] as tags, op.channel_key as channel
      from public.fin_order_postings op
      join public.fin_channels ch on ch.channel = op.channel_key
      left join public.fin_tags tg on tg.id = ch.tag_id
      left join public.orders o on o.channel = op.channel and o.id = op.order_id
     where (v_tag is null or ch.tag_id = v_tag)
       and (v_channel is null or op.channel_key = v_channel)
       and (v_q is null or lower(op.order_id) like '%' || v_q || '%' or lower(ch.name) like '%' || v_q || '%'
            or lower(coalesce(nullif(o.payload ->> 'customer', ''), o.buyer, '')) like '%' || v_q || '%')
  ),
  combined as (select * from docs union all select * from orders),
  filtered as (
    select * from combined e
     where case v_status
             when '' then true
             when 'unpaid' then e.status in ('open', 'partial')
             when 'overdue' then e.status in ('open', 'partial') and e.due_date < v_today
             else e.status = v_status
           end
  ),
  -- The three cards Jurnal shows, over everything regardless of the filters.
  stats as (
    select
      (select count(*) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial')) as unpaid_count,
      (select coalesce(sum(d.balance_due), 0) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial')) as unpaid_amount,
      (select count(*) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial') and d.due_date < v_today) as overdue_count,
      (select coalesce(sum(d.balance_due), 0) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial') and d.due_date < v_today) as overdue_amount,
      (select count(*) from public.fin_payment_allocations pa
         join public.fin_payments pm on pm.id = pa.payment_id and pm.status = 'posted' and pm.date >= v_today - 30
         join public.fin_documents d on d.id = pa.document_id and d.doc_type = 'sales_invoice')
      + (select count(*) from public.fin_order_postings op where op.state = 'posted' and op.order_date >= v_today - 30) as received_count,
      (select coalesce(sum(pa.amount), 0) from public.fin_payment_allocations pa
         join public.fin_payments pm on pm.id = pa.payment_id and pm.status = 'posted' and pm.date >= v_today - 30
         join public.fin_documents d on d.id = pa.document_id and d.doc_type = 'sales_invoice')
      + (select coalesce(sum(op.gross), 0) from public.fin_order_postings op where op.state = 'posted' and op.order_date >= v_today - 30) as received_amount
  )
  select jsonb_build_object(
           'total', (select count(*) from filtered),
           'stats', (select to_jsonb(s) from stats s),
           'rows', coalesce((
             select jsonb_agg(jsonb_build_object(
                      'kind', x.kind, 'id', x.id, 'number', x.number, 'ref', x.ref, 'date', x.date,
                      'due_date', x.due_date, 'customer', x.customer, 'status', x.status,
                      'balance_due', x.balance_due, 'total', x.total, 'tags', to_jsonb(x.tags), 'channel', x.channel)
                      order by x.date desc, x.created_at desc, x.number desc)
               from (select * from filtered order by date desc, created_at desc, number desc
                      limit v_limit offset v_offset) x), '[]'::jsonb))
    into v_result;
  return v_result;
end;
$function$;
