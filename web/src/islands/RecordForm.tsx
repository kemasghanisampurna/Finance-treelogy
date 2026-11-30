import { useState } from "react";
import { toast } from "sonner";

import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle, DialogTrigger } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { Textarea } from "@/components/ui/textarea";
import { go, reload, write } from "@/lib/client";
import type { AccountCategoryKey, AccountOption } from "@/lib/types";

import { AccountSelect } from "./combobox";
import { MoneyInput, NumberInput } from "./inputs";
import { FormError, Spinner, type SubmitLike } from "./ui";

export type Field = {
  name: string;
  label: string;
  type?: "text" | "email" | "password" | "textarea" | "number" | "money" | "date" | "month" | "select" | "account" | "switch";
  options?: { value: string; label: string }[];
  /** For type "account": which categories may be chosen. */
  categories?: AccountCategoryKey[];
  required?: boolean;
  hint?: string;
  placeholder?: string;
  /** Span the full width of the form grid. */
  wide?: boolean;
  /** Only show when another field currently has this value. */
  showIf?: { field: string; equals: string | boolean };
  maxLength?: number;
  autoComplete?: string;
};

type Values = Record<string, string | number | boolean | null>;

type Props = {
  fields: Field[];
  initial?: Values;
  /** Write operation the values are sent to. */
  op: string;
  /** Extra arguments sent along unchanged (an id, a fixed type…). */
  fixed?: Record<string, unknown>;
  submitLabel?: string;
  success?: string;
  /** Where to go after saving; "{id}" is replaced by the operation's result. Refreshes the page when omitted. */
  href?: string;
  cancelHref?: string;
  accounts?: AccountOption[];
  /** Render behind a button, in a dialog, instead of inline. */
  dialog?: { trigger: string; title: string; description?: string; triggerClass?: string };
};

function defaults(fields: Field[], initial: Values | undefined): Values {
  const values: Values = {};
  for (const field of fields) {
    const given = initial?.[field.name];
    if (given !== undefined && given !== null) {
      values[field.name] = field.type === "month" && typeof given === "string" ? given.slice(0, 7) : given;
    } else if (field.type === "switch") values[field.name] = false;
    else if (field.type === "number" || field.type === "money") values[field.name] = 0;
    else if (field.type === "account") values[field.name] = null;
    else values[field.name] = "";
  }
  return values;
}

/**
 * A form described by data: the page lists the fields and names the API
 * operation; this renders the inputs, sends the values, shows the server's
 * message when it refuses, and refreshes or moves on when it accepts.
 * Used for every simple record (contact, account, tax, asset, user, settings).
 */
export default function RecordForm({ fields, initial, op, fixed, submitLabel = "Save", success, href, cancelHref, accounts = [], dialog }: Props) {
  const [values, setValues] = useState<Values>(() => defaults(fields, initial));
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [open, setOpen] = useState(false);

  const set = (name: string, value: string | number | boolean | null) => setValues((current) => ({ ...current, [name]: value }));
  const visible = fields.filter((field) => !field.showIf || values[field.showIf.field] === field.showIf.equals);

  async function submit(event: SubmitLike) {
    event.preventDefault();
    setError(null);
    const missing = visible.find((field) => field.required && (values[field.name] === "" || values[field.name] === null));
    if (missing) return setError(`${missing.label} is required.`);

    const args: Record<string, unknown> = { ...fixed };
    for (const field of visible) {
      const value = values[field.name];
      args[field.name] = field.type === "month" && typeof value === "string" && value ? `${value}-01` : value;
    }
    setPending(true);
    const result = await write<unknown>(op, args);
    setPending(false);
    if (!result.ok) return setError(result.error);
    if (success) toast.success(success);
    setOpen(false);
    if (dialog && !initial) setValues(defaults(fields, initial));
    await (href ? go(href.replace("{id}", typeof result.data === "string" ? result.data : "")) : reload());
  }

  const form = (
    <form onSubmit={submit} className="space-y-4" noValidate>
      <div className="grid gap-4 sm:grid-cols-2">
        {visible.map((field) => {
          const id = `rf-${op}-${field.name}`;
          const value = values[field.name];
          const type = field.type ?? "text";
          return (
            <div key={field.name} className={`space-y-1.5 ${field.wide || type === "textarea" ? "sm:col-span-2" : ""}`}>
              {type === "switch" ? (
                <div className="flex items-center gap-2.5 pt-1">
                  <Switch id={id} checked={Boolean(value)} onCheckedChange={(checked) => set(field.name, checked)} />
                  <Label htmlFor={id} className="font-normal">{field.label}</Label>
                </div>
              ) : (
                <>
                  <Label htmlFor={id}>
                    {field.label}
                    {field.required ? <span className="text-negative"> *</span> : null}
                  </Label>
                  {type === "textarea" ? (
                    <Textarea id={id} value={String(value ?? "")} onChange={(e) => set(field.name, e.target.value)} rows={3} maxLength={field.maxLength ?? 1000} placeholder={field.placeholder} />
                  ) : type === "money" ? (
                    <MoneyInput id={id} value={Number(value) || 0} onChange={(n) => set(field.name, n)} />
                  ) : type === "number" ? (
                    <NumberInput id={id} value={Number(value) || 0} onChange={(n) => set(field.name, n)} />
                  ) : type === "select" ? (
                    <select id={id} className="field" value={String(value ?? "")} onChange={(e) => set(field.name, e.target.value)}>
                      {field.required ? null : <option value="">{field.placeholder ?? "–"}</option>}
                      {(field.options ?? []).map((option) => (
                        <option key={option.value} value={option.value}>{option.label}</option>
                      ))}
                    </select>
                  ) : type === "account" ? (
                    <AccountSelect id={id} accounts={accounts} categories={field.categories} value={(value as string | null) ?? null} onChange={(v) => set(field.name, v)} clearable={!field.required} placeholder={field.placeholder ?? "Choose an account"} />
                  ) : (
                    <Input
                      id={id}
                      type={type}
                      value={String(value ?? "")}
                      onChange={(e) => set(field.name, e.target.value)}
                      maxLength={field.maxLength ?? 200}
                      placeholder={field.placeholder}
                      autoComplete={field.autoComplete ?? "off"}
                    />
                  )}
                </>
              )}
              {field.hint ? <p className="text-xs text-muted-foreground">{field.hint}</p> : null}
            </div>
          );
        })}
      </div>
      <FormError message={error} />
      {dialog ? (
        <DialogFooter>
          <Button type="button" variant="outline" onClick={() => setOpen(false)} disabled={pending}>Cancel</Button>
          <Button type="submit" disabled={pending}>{pending ? <Spinner /> : null}{submitLabel}</Button>
        </DialogFooter>
      ) : (
        <div className="flex flex-wrap justify-end gap-2">
          {cancelHref ? <a href={cancelHref} className="btn btn-outline">Cancel</a> : null}
          <Button type="submit" disabled={pending}>{pending ? <Spinner /> : null}{submitLabel}</Button>
        </div>
      )}
    </form>
  );

  if (!dialog) return form;
  return (
    <Dialog open={open} onOpenChange={(next) => !pending && setOpen(next)}>
      <DialogTrigger asChild>
        <button type="button" className={dialog.triggerClass ?? "btn btn-outline"}>{dialog.trigger}</button>
      </DialogTrigger>
      <DialogContent className="sm:max-w-xl">
        <DialogHeader>
          <DialogTitle>{dialog.title}</DialogTitle>
          {dialog.description ? <DialogDescription>{dialog.description}</DialogDescription> : null}
        </DialogHeader>
        {form}
      </DialogContent>
    </Dialog>
  );
}
