import {
  BanknoteIcon, BookOpenTextIcon, ListChecksIcon, Building2Icon, ChartColumnIcon, LandmarkIcon, LayoutDashboardIcon,
  ListTreeIcon, PackageIcon, ReceiptTextIcon, SettingsIcon, ShoppingBagIcon, ShoppingCartIcon, UsersIcon,
  type LucideIcon,
} from "lucide-react";

export type NavItem = { href: string; label: string; icon: LucideIcon };
export type NavGroup = { label: string; items: NavItem[] };

/** The menu, in the order a finance team works through it. */
export const NAV: NavGroup[] = [
  {
    label: "Overview",
    items: [
      { href: "/", label: "Dashboard", icon: LayoutDashboardIcon },
      { href: "/laporan", label: "Reports", icon: ChartColumnIcon },
    ],
  },
  {
    label: "Transactions",
    items: [
      { href: "/kas-bank", label: "Cash & bank", icon: LandmarkIcon },
      { href: "/penjualan", label: "Sales", icon: ShoppingBagIcon },
      { href: "/pembelian", label: "Purchases", icon: ShoppingCartIcon },
      { href: "/biaya", label: "Expenses", icon: ReceiptTextIcon },
    ],
  },
  {
    label: "Lists",
    items: [
      { href: "/kontak", label: "Contacts", icon: UsersIcon },
      { href: "/produk", label: "Products", icon: PackageIcon },
      { href: "/aset-tetap", label: "Fixed assets", icon: Building2Icon },
      { href: "/daftar-lain", label: "Other lists", icon: ListChecksIcon },
    ],
  },
  {
    label: "Accounting",
    items: [
      { href: "/akun", label: "Chart of accounts", icon: ListTreeIcon },
      { href: "/jurnal", label: "Journal entries", icon: BookOpenTextIcon },
      { href: "/pengaturan", label: "Settings", icon: SettingsIcon },
    ],
  },
];

export const QUICK_CREATE: NavItem[] = [
  { href: "/penjualan/faktur/baru", label: "Sales invoice", icon: ShoppingBagIcon },
  { href: "/pembelian/baru", label: "Purchase invoice", icon: ShoppingCartIcon },
  { href: "/biaya/baru", label: "Expense", icon: ReceiptTextIcon },
  { href: "/kas-bank/terima-uang/baru", label: "Receive money", icon: BanknoteIcon },
  { href: "/kas-bank/kirim-uang/baru", label: "Pay money", icon: BanknoteIcon },
  { href: "/kas-bank/transfer/baru", label: "Transfer funds", icon: LandmarkIcon },
  { href: "/penjualan/pencairan/baru", label: "Marketplace payout", icon: LandmarkIcon },
  { href: "/jurnal/baru", label: "Journal entry", icon: BookOpenTextIcon },
];

export function isActive(pathname: string, href: string): boolean {
  return href === "/" ? pathname === "/" : pathname === href || pathname.startsWith(`${href}/`);
}
