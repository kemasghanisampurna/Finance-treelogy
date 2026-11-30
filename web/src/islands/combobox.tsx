
import { CheckIcon, ChevronsUpDownIcon, XIcon } from "lucide-react";
import { useMemo, useState } from "react";

import { Button } from "@/components/ui/button";
import { Command, CommandEmpty, CommandGroup, CommandInput, CommandItem, CommandList } from "@/components/ui/command";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { CATEGORY_NAME } from "@/lib/constants";
import type { AccountCategoryKey, AccountOption, ContactOption, ProductOption } from "@/lib/types";
import { cn } from "@/lib/utils";

export type ComboOption = {
  value: string;
  label: string;
  /** Shown before the label in a quieter face (an account code, a SKU). */
  code?: string;
  hint?: string;
  group?: string;
  disabled?: boolean;
};

type ComboboxProps = {
  options: ComboOption[];
  value: string | null;
  onChange: (value: string | null) => void;
  placeholder?: string;
  searchPlaceholder?: string;
  emptyText?: string;
  clearable?: boolean;
  disabled?: boolean;
  invalid?: boolean;
  id?: string;
  className?: string;
  "aria-label"?: string;
};

/** Searchable single-select. The list is filtered on code, label and hint. */
export function Combobox({
  options, value, onChange, placeholder = "Choose…", searchPlaceholder = "Search…", emptyText = "Nothing found.",
  clearable, disabled, invalid, id, className, ...rest
}: ComboboxProps) {
  const [open, setOpen] = useState(false);
  const selected = useMemo(() => options.find((option) => option.value === value) ?? null, [options, value]);
  const groups = useMemo(() => {
    const map = new Map<string, ComboOption[]>();
    for (const option of options) {
      const key = option.group ?? "";
      const list = map.get(key);
      if (list) list.push(option);
      else map.set(key, [option]);
    }
    return [...map.entries()];
  }, [options]);

  return (
    <Popover open={open} onOpenChange={setOpen}>
      <div className={cn("relative", className)}>
        <PopoverTrigger asChild>
          <Button
            id={id}
            type="button"
            variant="outline"
            role="combobox"
            aria-expanded={open}
            aria-invalid={invalid || undefined}
            aria-label={rest["aria-label"]}
            disabled={disabled}
            className={cn("h-8 w-full justify-between gap-2 px-2.5 font-normal", clearable && selected && "pr-14")}
          >
            {selected ? (
              <span className="flex min-w-0 items-baseline gap-1.5">
                {selected.code ? <span className="shrink-0 font-mono text-xs text-muted-foreground">{selected.code}</span> : null}
                <span className="truncate">{selected.label}</span>
              </span>
            ) : (
              <span className="truncate text-muted-foreground">{placeholder}</span>
            )}
            <ChevronsUpDownIcon className="size-3.5 shrink-0 opacity-50" aria-hidden />
          </Button>
        </PopoverTrigger>
        {clearable && selected && !disabled ? (
          <button
            type="button"
            aria-label="Clear selection"
            onClick={() => onChange(null)}
            className="absolute top-1/2 right-7 grid size-5 -translate-y-1/2 place-items-center rounded text-muted-foreground hover:bg-muted hover:text-foreground"
          >
            <XIcon className="size-3.5" />
          </button>
        ) : null}
      </div>
      <PopoverContent align="start" className="w-(--radix-popover-trigger-width) min-w-72 p-0">
        <Command
          filter={(itemValue, search, keywords) => {
            const haystack = `${itemValue} ${(keywords ?? []).join(" ")}`.toLowerCase();
            return search
              .toLowerCase()
              .split(/\s+/)
              .filter(Boolean)
              .every((term) => haystack.includes(term))
              ? 1
              : 0;
          }}
        >
          <CommandInput placeholder={searchPlaceholder} />
          <CommandList>
            <CommandEmpty>{emptyText}</CommandEmpty>
            {groups.map(([group, items]) => (
              <CommandGroup key={group || "all"} heading={group || undefined}>
                {items.map((option) => (
                  <CommandItem
                    key={option.value}
                    value={option.value}
                    keywords={[option.code ?? "", option.label, option.hint ?? ""]}
                    disabled={option.disabled}
                    onSelect={() => {
                      onChange(option.value);
                      setOpen(false);
                    }}
                  >
                    <span className="flex min-w-0 flex-1 items-baseline gap-2">
                      {option.code ? <span className="shrink-0 font-mono text-xs text-muted-foreground">{option.code}</span> : null}
                      <span className="truncate">{option.label}</span>
                      {option.hint ? <span className="ml-auto shrink-0 text-xs text-muted-foreground">{option.hint}</span> : null}
                    </span>
                    <CheckIcon className={cn("size-4", option.value === value ? "opacity-100" : "opacity-0")} aria-hidden />
                  </CommandItem>
                ))}
              </CommandGroup>
            ))}
          </CommandList>
        </Command>
      </PopoverContent>
    </Popover>
  );
}

type SelectProps = Omit<ComboboxProps, "options">;

/** Account picker, grouped by category. `categories` narrows and orders the groups. */
export function AccountSelect({
  accounts, categories, ...props
}: SelectProps & { accounts: AccountOption[]; categories?: AccountCategoryKey[] | null }) {
  const options = useMemo(() => {
    const allowed = categories ? new Set(categories) : null;
    const rank = new Map((categories ?? []).map((key, index) => [key, index]));
    return accounts
      .filter((account) => (account.is_active || account.id === props.value) && (!allowed || allowed.has(account.category)))
      .sort((a, b) => (rank.get(a.category) ?? 0) - (rank.get(b.category) ?? 0) || 0)
      .map<ComboOption>((account) => ({
        value: account.id,
        label: account.name,
        code: account.code,
        group: CATEGORY_NAME[account.category],
      }));
  }, [accounts, categories, props.value]);
  return (
    <Combobox
      options={options}
      placeholder="Choose an account"
      searchPlaceholder="Search account code or name…"
      emptyText="No account found."
      {...props}
    />
  );
}

export function ContactSelect({
  contacts, kind = "any", ...props
}: SelectProps & { contacts: ContactOption[]; kind?: "customer" | "supplier" | "any" }) {
  const options = useMemo(
    () =>
      contacts
        .filter((contact) => contact.is_active || contact.id === props.value)
        // The matching kind comes first, but nobody is hidden: a supplier can also be a customer.
        .map((contact) => ({
          contact,
          match: kind === "any" || (kind === "customer" ? contact.is_customer : contact.is_supplier),
        }))
        .sort((a, b) => Number(b.match) - Number(a.match))
        .map<ComboOption>(({ contact, match }) => ({
          value: contact.id,
          label: contact.name,
          hint: contact.company || undefined,
          group: kind === "any" ? undefined : match ? (kind === "customer" ? "Customers" : "Vendors") : "Other contacts",
        })),
    [contacts, kind, props.value],
  );
  return (
    <Combobox
      options={options}
      placeholder="Choose a contact"
      searchPlaceholder="Search contact name…"
      emptyText="No contact found. Add one under Contacts."
      {...props}
    />
  );
}

export function ProductSelect({ products, ...props }: SelectProps & { products: ProductOption[] }) {
  const options = useMemo(
    () =>
      products
        .filter((product) => product.is_active || product.id === props.value)
        .map<ComboOption>((product) => ({
          value: product.id,
          label: product.name,
          code: product.sku,
          hint: product.kind === "bundle" ? "Bundle" : product.kind === "service" ? "Service" : undefined,
        })),
    [products, props.value],
  );
  return (
    <Combobox
      options={options}
      placeholder="Choose a product"
      searchPlaceholder="Search product SKU or name…"
      emptyText="No product found."
      {...props}
    />
  );
}
