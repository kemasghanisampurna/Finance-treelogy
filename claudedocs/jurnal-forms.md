# Mekari Jurnal create forms → Treelogy Finance

Read from my.jurnal.id on 2026-11-30 (forms opened, nothing saved). Each form lists
Jurnal's inputs; **bold** = missing in Finance at the time of the survey.

## Sales (`/invoices/new`, `/sales_orders/new`, `/sales_quotes/new`)
Shared header: Customer*, **Email**, **Shipping info** (toggle → **shipping address,
shipping date, ship via, tracking no., shipping fee**), **Billing address**,
Transaction date, Due date (quote: **Expiry date**), **Term** (Net 7 …, Custom),
**Transaction no.** ([Auto] or typed), **Customer reference no.**, **Tag**,
**Warehouse** (not on quote), Currency (IDR), Price includes tax.
Lines: Product, Description, Qty, **Units**, Unit price, Discount, Tax, Amount.
Footer: **Message**, Memo, **Attachments**; Subtotal, **Discount per lines**,
**Discount (% / Rp)**, Total, **Withholding (Rp/% + account)** (invoice only),
**Deposit (amount + deposit-to account)** (invoice, order), Balance due.
- **Sales order** and **Sales quote** are documents Finance did not have.

## Purchases (`/purchases/new`, `/purchase_orders/new`, `/purchase_quotes/new`,
`/purchase_requests/new`, `/v3/purchases/merged_invoices/new`)
Purchase invoice / order / quote: as Sales, with Vendor*, **Vendor reference number**,
no line discount, no invoice discount. Withholding on invoice; Deposit on invoice, order.
- **Purchase request**: **Procurement staff***, **Email***, Transaction date, Due date,
  **Urgency level*** (Low/Medium/High), Transaction no., **Related budget year**, Tags;
  lines Product, Description, Qty, Units; Message, Memo, Attachments; Total items.
- **Join invoice**: Vendor*, Email, Billing address, Transaction date, **Due date***,
  Transaction no., **Terms of payment**; lines = purchase invoices (Description, Due
  date, Status, Amount billed, Remaining billed); Message, Memo; Total remaining billed.

## Expenses (`/expenses/new`)
**Pay from***, **Pay later**, Beneficiary, **Billing address**, Transaction date,
Due date, **Term**, **Payment method**, **Expense no.**, **Tags**, Price includes tax;
lines Expense account, Description, Tax, Amount; Memo, Attachments; Subtotal, Total,
**Insert withholding amount**, Total.

## Cash & bank
- **Transfer funds**: Transfer from, Deposit to*, Amount, Memo, **Tags**,
  **Transaction no.**, Transaction date, Attachments.
- **Receive money**: Deposit to*, **Payer**, Transaction date, **Transaction no.**,
  **Tags**, Price includes tax; lines Receive from (account), Description, Tax, Amount;
  Memo, Attachments; Subtotal, Total.
- **Pay money**: Pay from*, **Payee**, Transaction date, **Transaction no.**, **Tags**,
  Price includes tax; lines Payment for (**Account | Expense**), Description, Tax,
  Amount; Memo, Attachments; Subtotal, Total, **Insert withholding amount**.
- **New cash & bank account**: Account name*, Account code, Account category, Currency,
  **Sub-account of**, Bank name, **Tax**, Description, Account access.

## Contacts (`/v3/contacts/new`)
Display name*, Contact type* (Customer, Vendor, Employee, Others), **Contact group**;
General: **Full name (salutation, first, middle, last)**, **Identity type + number**,
Email (**several**), **Handphone**, **Telephone**, **Fax**, Billing address,
**Delivery address (same as billing)**, **Other info**; Tax: **Indonesian / foreign
citizen**, NPWP/NIK, **NITKU**; Bank: **bank name, branch, holder, account number
(several)**; Account mapping: **Account receivable**, **Account payable**,
**Default payment term**.

## Products (`/v3/products/new`)
Product name*, Product code/SKU, **Barcode**, Unit*, Product category,
**Description**, Product type* (Single / Bundle), Inventory tracking (Track / Untrack),
**Image**; **I buy this item** → Unit buy price, **Purchases account**, **Default buy
tax**; **I sell this item** → Unit sell price, Sales account, **Default sell tax**.

## Fixed assets (`/asset_managements/new`)
Asset name*, **Asset number***, Fixed asset account*, Description, Acquisition date,
Acquisition cost, **Account credited**, **Tags**; Depreciation: **Non-depreciable
asset**, **Method**, Useful life (years), **Rate/year**, Depreciation account,
Accumulated depreciation account, **Accumulated depreciation (opening)**, **As at date**.

## Chart of accounts (`/accounts/new`), Journal entry (`/journal_entries/new`)
Account: Account name*, Account code, Account category, **Sub-account of**, **Tax**,
Description, Account access. Journal entry: done 2026-11-30 (number, date, tags,
lines, memo, totals).

## Other lists (`/v3/company/lists`)
**Tag categories**, Transactions, **Product categories**, **Payment methods**, Units,
**Cutoff periods**, **Recurring schedules**, Period lock & closing book,
**Attachments**, Taxes, **Terms**, **Currencies**.

## Not carried over (decided)
Currency (Treelogy books only IDR), Warehouse (no stock by location), Account access
by user (Finance roles cover it), Mekari Pay.
