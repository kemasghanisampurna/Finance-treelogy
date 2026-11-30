import { PlusIcon, Trash2Icon } from "lucide-react";
import { useState } from "react";
import { toast } from "sonner";

import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { go, write } from "@/lib/client";
import { formatRupiah } from "@/lib/format";
import type { AccountOption, ProductOption } from "@/lib/types";

import { AccountSelect, ProductSelect } from "./combobox";
import { MoneyInput, NumberInput } from "./inputs";
import { FormError, Spinner, type SubmitLike } from "./ui";

type Initial = {
  id: string; sku: string; name: string; kind: "goods" | "service" | "bundle"; unit: string; sell_price: number; buy_price: number;
  unit_cost: number; track_inventory: boolean; sales_account_id: string | null; cogs_account_id: string | null;
  inventory_account_id: string | null; is_active: boolean; components: { component_id: string; qty: number }[];
  category?: string; min_stock?: number;
};
type Component = { key: number; component_id: string | null; qty: number };
let nextKey = 1;

export default function ProductForm({ accounts, products, initial }: { accounts: AccountOption[]; products: ProductOption[]; initial?: Initial }) {
  const [sku, setSku] = useState(initial?.sku ?? "");
  const [name, setName] = useState(initial?.name ?? "");
  const [kind, setKind] = useState<Initial["kind"]>(initial?.kind ?? "goods");
  const [unit, setUnit] = useState(initial?.unit ?? "pcs");
  const [category, setCategory] = useState(initial?.category ?? "");
  const [minStock, setMinStock] = useState(initial?.min_stock ?? 0);
  const [sellPrice, setSellPrice] = useState(initial?.sell_price ?? 0);
  const [buyPrice, setBuyPrice] = useState(initial?.buy_price ?? 0);
  const [unitCost, setUnitCost] = useState(initial?.unit_cost ?? 0);
  const [track, setTrack] = useState(initial?.track_inventory ?? true);
  const [active, setActive] = useState(initial?.is_active ?? true);
  const [salesAccount, setSalesAccount] = useState(initial?.sales_account_id ?? null);
  const [cogsAccount, setCogsAccount] = useState(initial?.cogs_account_id ?? null);
  const [inventoryAccount, setInventoryAccount] = useState(initial?.inventory_account_id ?? null);
  const [components, setComponents] = useState<Component[]>(() => (initial?.components ?? []).map((c) => ({ key: nextKey++, ...c })));
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const goods = products.filter((p) => p.kind === "goods" && p.id !== initial?.id);
  const bundleCost = components.reduce((sum, c) => sum + c.qty * (products.find((p) => p.id === c.component_id)?.unit_cost ?? 0), 0);

  async function submit(event: SubmitLike) {
    event.preventDefault();
    setError(null);
    if (!sku.trim() || !name.trim()) return setError("SKU and product name are required.");
    if (kind === "bundle" && components.filter((c) => c.component_id).length === 0) return setError("A bundle needs at least one component.");
    setPending(true);
    const result = await write<string>("product.save", {
      id: initial?.id, sku: sku.trim(), name: name.trim(), kind, unit, category: category.trim(), min_stock: kind === "goods" ? minStock : 0,
      sell_price: sellPrice, buy_price: buyPrice,
      unit_cost: kind === "goods" ? unitCost : 0, track_inventory: track, is_active: active,
      sales_account_id: salesAccount, cogs_account_id: cogsAccount, inventory_account_id: inventoryAccount,
      components: kind === "bundle" ? components.filter((c) => c.component_id) : [],
    });
    if (!result.ok) {
      setError(result.error);
      setPending(false);
      return;
    }
    toast.success(initial ? "Product updated." : "Product saved.");
    await go(`/produk/${result.data}`);
  }

  return (
    <form onSubmit={submit} className="space-y-6" noValidate>
      <section className="card grid gap-4 p-4 md:grid-cols-2 xl:grid-cols-4">
        <div className="space-y-1.5">
          <Label htmlFor="pr-sku">SKU<span className="text-negative"> *</span></Label>
          <Input id="pr-sku" value={sku} onChange={(e) => setSku(e.target.value)} maxLength={80} className="font-mono" />
          <p className="text-xs text-muted-foreground">Must match the SKU in the omnichannel system so channel sales find this product.</p>
        </div>
        <div className="space-y-1.5 xl:col-span-2">
          <Label htmlFor="pr-name">Name<span className="text-negative"> *</span></Label>
          <Input id="pr-name" value={name} onChange={(e) => setName(e.target.value)} maxLength={200} />
        </div>
        <div className="space-y-1.5">
          <Label htmlFor="pr-kind">Type</Label>
          <select id="pr-kind" className="field" value={kind} onChange={(e) => setKind(e.target.value as Initial["kind"])}>
            <option value="goods">Goods</option>
            <option value="bundle">Bundle (several goods combined)</option>
            <option value="service">Service</option>
          </select>
        </div>
        <div className="space-y-1.5"><Label htmlFor="pr-sell">Sell price</Label><MoneyInput id="pr-sell" value={sellPrice} onChange={setSellPrice} /></div>
        {kind === "goods" ? (
          <>
            <div className="space-y-1.5"><Label htmlFor="pr-buy">Buy price</Label><MoneyInput id="pr-buy" value={buyPrice} onChange={setBuyPrice} /></div>
            <div className="space-y-1.5">
              <Label htmlFor="pr-cost">Unit cost</Label>
              <MoneyInput id="pr-cost" value={unitCost} onChange={setUnitCost} />
              <p className="text-xs text-muted-foreground">Standard cost. Used for COGS and inventory value.</p>
            </div>
          </>
        ) : null}
        <div className="space-y-1.5"><Label htmlFor="pr-unit">Unit</Label><Input id="pr-unit" value={unit} onChange={(e) => setUnit(e.target.value)} maxLength={20} /></div>
        <div className="space-y-1.5"><Label htmlFor="pr-category">Category</Label><Input id="pr-category" value={category} onChange={(e) => setCategory(e.target.value)} maxLength={60} placeholder="e.g. Capsules, Oil, Powder" /></div>
        {kind === "goods" ? (
          <div className="space-y-1.5">
            <Label htmlFor="pr-min">Minimum stock</Label>
            <NumberInput id="pr-min" value={minStock} onChange={setMinStock} />
            <p className="text-xs text-muted-foreground">Below this the product counts as low on stock.</p>
          </div>
        ) : null}
        <div className="flex flex-wrap items-center gap-x-6 gap-y-2 md:col-span-2 xl:col-span-4">
          {kind === "goods" ? (
            <span className="flex items-center gap-2.5"><Switch id="pr-track" checked={track} onCheckedChange={setTrack} /><Label htmlFor="pr-track" className="font-normal">Track stock and inventory value</Label></span>
          ) : null}
          <span className="flex items-center gap-2.5"><Switch id="pr-active" checked={active} onCheckedChange={setActive} /><Label htmlFor="pr-active" className="font-normal">Active</Label></span>
        </div>
      </section>

      {kind === "bundle" ? (
        <section className="card">
          <header className="border-b px-4 py-3">
            <h2 className="text-base font-medium">Bundle components</h2>
            <p className="text-muted-foreground">When the bundle sells, the stock and cost of its components go down.</p>
          </header>
          <div className="overflow-x-auto">
            <table className="tbl min-w-[520px]">
              <thead><tr><th>Item</th><th className="right w-28">Quantity</th><th className="right w-40">Cost</th><th className="w-10"><span className="sr-only">Delete</span></th></tr></thead>
              <tbody>
                {components.map((c, index) => {
                  const cost = products.find((p) => p.id === c.component_id)?.unit_cost ?? 0;
                  return (
                    <tr key={c.key} className="[&>td]:py-2">
                      <td><ProductSelect aria-label={`Component ${index + 1}`} products={goods} value={c.component_id} onChange={(id) => setComponents((cur) => cur.map((x) => (x.key === c.key ? { ...x, component_id: id } : x)))} /></td>
                      <td><NumberInput aria-label={`Quantity of component ${index + 1}`} value={c.qty} onChange={(qty) => setComponents((cur) => cur.map((x) => (x.key === c.key ? { ...x, qty } : x)))} /></td>
                      <td className="right num">{formatRupiah(cost * c.qty)}</td>
                      <td><Button type="button" variant="ghost" size="icon" aria-label={`Delete component ${index + 1}`} onClick={() => setComponents((cur) => cur.filter((x) => x.key !== c.key))}><Trash2Icon /></Button></td>
                    </tr>
                  );
                })}
              </tbody>
              <tfoot><tr><td colSpan={2}>Bundle cost</td><td className="right num">{formatRupiah(bundleCost)}</td><td /></tr></tfoot>
            </table>
          </div>
          <div className="border-t p-4"><Button type="button" variant="outline" onClick={() => setComponents((cur) => [...cur, { key: nextKey++, component_id: null, qty: 1 }])}><PlusIcon />Add component</Button></div>
        </section>
      ) : null}

      <section className="card grid gap-4 p-4 md:grid-cols-3">
        <div className="md:col-span-3">
          <h2 className="text-base font-medium">Accounts</h2>
          <p className="text-muted-foreground">Leave empty to use the default accounts from Settings → Account mapping.</p>
        </div>
        <div className="space-y-1.5"><Label htmlFor="pr-acc-sales">Sales account</Label><AccountSelect id="pr-acc-sales" accounts={accounts} categories={["revenue", "other_income"]} value={salesAccount} onChange={setSalesAccount} clearable placeholder="Default" /></div>
        <div className="space-y-1.5"><Label htmlFor="pr-acc-cogs">COGS account</Label><AccountSelect id="pr-acc-cogs" accounts={accounts} categories={["cogs", "expense"]} value={cogsAccount} onChange={setCogsAccount} clearable placeholder="Default" /></div>
        {kind === "goods" ? (
          <div className="space-y-1.5"><Label htmlFor="pr-acc-inv">Inventory account</Label><AccountSelect id="pr-acc-inv" accounts={accounts} categories={["inventory"]} value={inventoryAccount} onChange={setInventoryAccount} clearable placeholder="Default" /></div>
        ) : null}
      </section>

      <FormError message={error} />
      <div className="flex flex-wrap justify-end gap-2">
        <a href={initial ? `/produk/${initial.id}` : "/produk"} className="btn btn-outline">Cancel</a>
        <Button type="submit" disabled={pending}>{pending ? <Spinner /> : null}{initial ? "Save changes" : "Save product"}</Button>
      </div>
    </form>
  );
}
