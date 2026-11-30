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
    label: "Ringkasan",
    items: [
      { href: "/", label: "Dasbor", icon: LayoutDashboardIcon },
      { href: "/laporan", label: "Laporan", icon: ChartColumnIcon },
    ],
  },
  {
    label: "Transaksi",
    items: [
      { href: "/kas-bank", label: "Kas & Bank", icon: LandmarkIcon },
      { href: "/penjualan", label: "Penjualan", icon: ShoppingBagIcon },
      { href: "/pembelian", label: "Pembelian", icon: ShoppingCartIcon },
      { href: "/biaya", label: "Biaya", icon: ReceiptTextIcon },
    ],
  },
  {
    label: "Data",
    items: [
      { href: "/kontak", label: "Kontak", icon: UsersIcon },
      { href: "/produk", label: "Produk", icon: PackageIcon },
      { href: "/aset-tetap", label: "Aset Tetap", icon: Building2Icon },
      { href: "/daftar-lain", label: "Daftar Lain", icon: ListChecksIcon },
    ],
  },
  {
    label: "Akuntansi",
    items: [
      { href: "/akun", label: "Daftar Akun", icon: ListTreeIcon },
      { href: "/jurnal", label: "Jurnal Umum", icon: BookOpenTextIcon },
      { href: "/pengaturan", label: "Pengaturan", icon: SettingsIcon },
    ],
  },
];

export const QUICK_CREATE: NavItem[] = [
  { href: "/penjualan/faktur/baru", label: "Faktur penjualan", icon: ShoppingBagIcon },
  { href: "/pembelian/baru", label: "Faktur pembelian", icon: ShoppingCartIcon },
  { href: "/biaya/baru", label: "Biaya", icon: ReceiptTextIcon },
  { href: "/kas-bank/terima-uang/baru", label: "Terima uang", icon: BanknoteIcon },
  { href: "/kas-bank/kirim-uang/baru", label: "Kirim uang", icon: BanknoteIcon },
  { href: "/kas-bank/transfer/baru", label: "Transfer uang", icon: LandmarkIcon },
  { href: "/penjualan/pencairan/baru", label: "Pencairan marketplace", icon: LandmarkIcon },
  { href: "/jurnal/baru", label: "Jurnal umum", icon: BookOpenTextIcon },
];

export function isActive(pathname: string, href: string): boolean {
  return href === "/" ? pathname === "/" : pathname === href || pathname.startsWith(`${href}/`);
}
