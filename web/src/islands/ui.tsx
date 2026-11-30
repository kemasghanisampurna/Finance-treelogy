import { DownloadIcon, Loader2Icon } from "lucide-react";
import { useState, useTransition } from "react";
import { toast } from "sonner";

import {
  AlertDialog, AlertDialogAction, AlertDialogCancel, AlertDialogContent, AlertDialogDescription, AlertDialogFooter,
  AlertDialogHeader, AlertDialogTitle, AlertDialogTrigger,
} from "@/components/ui/alert-dialog";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import type { Result } from "@/lib/types";

/** What a form's onSubmit handler needs from its event. */
export type SubmitLike = { preventDefault(): void; currentTarget: HTMLFormElement };

/** Runs an API write with a pending flag; failures surface as a toast unless handled. */
export function useAction() {
  const [pending, startTransition] = useTransition();

  function run<T>(
    action: () => Promise<Result<T>>,
    options: { success?: string; onSuccess?: (data: T) => void; onError?: (message: string) => void } = {},
  ) {
    startTransition(async () => {
      let result: Result<T>;
      try {
        result = await action();
      } catch {
        result = { ok: false, error: "Could not reach the server. Please try again." };
      }
      if (result.ok) {
        if (options.success) toast.success(options.success);
        options.onSuccess?.(result.data);
      } else if (options.onError) {
        options.onError(result.error);
      } else {
        toast.error(result.error);
      }
    });
  }

  return { pending, run };
}

export function Spinner({ className }: { className?: string }) {
  return <Loader2Icon className={`animate-spin ${className ?? ""}`} aria-hidden />;
}

export function FormError({ message, title = "Could not save yet" }: { message: string | null | undefined; title?: string }) {
  if (!message) return null;
  return (
    <Alert variant="destructive" role="alert">
      <AlertTitle>{title}</AlertTitle>
      <AlertDescription>{message}</AlertDescription>
    </Alert>
  );
}

/**
 * A button that asks before doing something that cannot be casually undone
 * (void, delete). `withReason` adds a note that ends up in the audit trail.
 */
export function ConfirmAction({
  children, title, description, confirmLabel = "Yes, continue", destructive = true, withReason, success, action, onDone,
}: {
  children: React.ReactNode;
  title: string;
  description: React.ReactNode;
  confirmLabel?: string;
  destructive?: boolean;
  withReason?: boolean;
  success?: string;
  action: (reason: string) => Promise<Result<unknown>>;
  onDone?: () => void;
}) {
  const [open, setOpen] = useState(false);
  const [reason, setReason] = useState("");
  const [error, setError] = useState<string | null>(null);
  const { pending, run } = useAction();

  return (
    <AlertDialog
      open={open}
      onOpenChange={(next) => {
        if (pending) return;
        setOpen(next);
        if (!next) {
          setReason("");
          setError(null);
        }
      }}
    >
      <AlertDialogTrigger asChild>{children}</AlertDialogTrigger>
      <AlertDialogContent>
        <AlertDialogHeader>
          <AlertDialogTitle>{title}</AlertDialogTitle>
          <AlertDialogDescription asChild>
            <div className="text-sm text-muted-foreground">{description}</div>
          </AlertDialogDescription>
        </AlertDialogHeader>
        {withReason ? (
          <div className="space-y-1.5">
            <Label htmlFor="confirm-reason">Reason (recorded in the activity log)</Label>
            <Textarea
              id="confirm-reason"
              value={reason}
              onChange={(event) => setReason(event.target.value)}
              rows={2}
              maxLength={300}
              placeholder="E.g. wrong amount entered"
            />
          </div>
        ) : null}
        <FormError message={error} title="Did not succeed" />
        <AlertDialogFooter>
          <AlertDialogCancel disabled={pending}>Cancel</AlertDialogCancel>
          <AlertDialogAction
            variant={destructive ? "destructive" : "default"}
            disabled={pending}
            onClick={(event) => {
              // Keep the dialog open until the server has answered.
              event.preventDefault();
              setError(null);
              run(() => action(reason.trim()), {
                success,
                onSuccess: () => {
                  setOpen(false);
                  setReason("");
                  onDone?.();
                },
                onError: setError,
              });
            }}
          >
            {pending ? <Spinner /> : null}
            {confirmLabel}
          </AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}


function csvCell(value: unknown): string {
  if (value === null || value === undefined) return "";
  const text = typeof value === "number" ? String(value) : String(value);
  // Neutralise spreadsheet formulas, then quote.
  const safe = /^[=+\-@\t\r]/.test(text) && typeof value !== "number" ? `'${text}` : text;
  return /[",\n\r;]/.test(safe) ? `"${safe.replace(/"/g, '""')}"` : safe;
}

/** Downloads the rows already on the page as a CSV that Excel opens correctly. */
export function ExportCsvButton({
  filename, columns, rows, label = "Export CSV",
}: {
  filename: string;
  columns: { key: string; label: string }[];
  rows: Record<string, unknown>[];
  label?: string;
}) {
  return (
    <Button
      variant="outline"
      disabled={rows.length === 0}
      onClick={() => {
        const lines = [
          columns.map((column) => csvCell(column.label)).join(","),
          ...rows.map((row) => columns.map((column) => csvCell(row[column.key])).join(",")),
        ];
        // The BOM makes Excel read UTF-8.
        const blob = new Blob(["﻿", lines.join("\r\n")], { type: "text/csv;charset=utf-8" });
        const url = URL.createObjectURL(blob);
        const link = document.createElement("a");
        link.href = url;
        link.download = filename.endsWith(".csv") ? filename : `${filename}.csv`;
        document.body.append(link);
        link.click();
        link.remove();
        URL.revokeObjectURL(url);
      }}
    >
      <DownloadIcon aria-hidden />
      {label}
    </Button>
  );
}
