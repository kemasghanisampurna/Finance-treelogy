import { FileIcon, FileImageIcon, FileSpreadsheetIcon, FileTextIcon, PaperclipIcon, Trash2Icon, UploadIcon } from "lucide-react";
import { useRef, useState } from "react";
import { toast } from "sonner";

import { compressFile, formatBytes } from "@/lib/compress";

import { Spinner } from "./ui";

export type Attachment = { id: string; file_name: string; mime_type: string; size_bytes: number; original_bytes?: number; stored_bytes?: number };
export type OwnerType = "document" | "journal" | "payment" | "asset" | "contact" | "product";

/** What Jurnal accepts: Excel, Word, PDF, JPG, PNG, ZIP (and CSV, WebP), up to 20 MB each, 5 per transaction. */
export const ACCEPT = ".pdf,.jpg,.jpeg,.png,.webp,.zip,.xls,.xlsx,.csv,.doc,.docx";
export const MAX_FILES = 5;
const MAX_BYTES = 20 * 1024 * 1024;

const size = formatBytes;
function Icon({ mime }: { mime: string }) {
  const cls = "size-4 shrink-0 text-muted-foreground";
  if (mime.startsWith("image/")) return <FileImageIcon className={cls} aria-hidden="true" />;
  if (mime.includes("sheet") || mime.includes("excel") || mime.includes("csv")) return <FileSpreadsheetIcon className={cls} aria-hidden="true" />;
  if (mime.includes("pdf") || mime.includes("word")) return <FileTextIcon className={cls} aria-hidden="true" />;
  return <FileIcon className={cls} aria-hidden="true" />;
}

/** Checks files against Jurnal's rules; returns the first problem in words, or null. */
export function checkFiles(files: File[], already: number): string | null {
  if (already + files.length > MAX_FILES) return `At most ${MAX_FILES} files per transaction.`;
  const big = files.find((f) => f.size > MAX_BYTES);
  if (big) return `${big.name} is larger than 20 MB.`;
  return null;
}

/**
 * Compresses each file (see lib/compress), uploads it to a saved transaction,
 * reports each failure and returns how many made it.
 */
export async function uploadFiles(ownerType: OwnerType, ownerId: string, files: File[]): Promise<number> {
  let done = 0;
  let before = 0;
  let after = 0;
  for (const picked of files) {
    const { file, originalName, originalBytes } = await compressFile(picked);
    const params = new URLSearchParams({
      owner_type: ownerType, owner_id: ownerId, name: file.name,
      original_name: originalName, original_bytes: String(originalBytes),
    });
    const response = await fetch(`/api/files?${params}`, {
      method: "POST", body: file, credentials: "same-origin",
      headers: { "content-type": file.type || "application/octet-stream", "x-requested-with": "fin" },
    }).catch(() => null);
    if (response?.ok) {
      done++;
      before += originalBytes;
      after += file.size;
    } else {
      const body = await response?.json().catch(() => null);
      toast.error(`${file.name}: ${body?.error ?? "could not be uploaded."}`);
    }
  }
  if (done && after < before) toast.message(`Compressed ${formatBytes(before)} to ${formatBytes(after)} (${Math.round((1 - after / before) * 100)}% smaller), same quality.`);
  return done;
}

function DropZone({ onFiles, disabled, busy }: { onFiles: (files: File[]) => void; disabled?: boolean; busy?: boolean }) {
  const input = useRef<HTMLInputElement>(null);
  const [over, setOver] = useState(false);
  return (
    <div
      onDragOver={(e) => { e.preventDefault(); if (!disabled) setOver(true); }}
      onDragLeave={() => setOver(false)}
      onDrop={(e) => { e.preventDefault(); setOver(false); if (!disabled) onFiles([...e.dataTransfer.files]); }}
      className={`flex flex-wrap items-center gap-3 rounded-lg border border-dashed px-3 py-2.5 text-sm transition-colors ${over ? "border-primary bg-primary/5" : ""} ${disabled ? "opacity-60" : ""}`}
    >
      <button type="button" className="btn btn-outline btn-sm" disabled={disabled} onClick={() => input.current?.click()}>
        {busy ? <Spinner /> : <UploadIcon aria-hidden="true" />}Choose file
      </button>
      <span className="text-muted-foreground">or drag &amp; drop here</span>
      <input ref={input} type="file" multiple accept={ACCEPT} className="sr-only" tabIndex={-1}
        onChange={(e) => { onFiles([...(e.target.files ?? [])]); e.target.value = ""; }} />
      <p className="w-full text-xs text-muted-foreground">Excel, Word, PDF, JPG, PNG, CSV or ZIP · up to {MAX_FILES} files, 20 MB each · compressed automatically, same quality.</p>
    </div>
  );
}

/** Files picked on a form that is not saved yet; they are uploaded right after it is. */
export function PendingFiles({ files, onChange, already = 0 }: { files: File[]; onChange: (files: File[]) => void; already?: number }) {
  return (
    <div className="space-y-2">
      {files.length ? (
        <ul className="divide-y rounded-lg border text-sm">
          {files.map((f, i) => (
            <li key={`${f.name}-${i}`} className="flex items-center gap-2 px-3 py-2">
              <Icon mime={f.type} /><span className="min-w-0 flex-1 truncate">{f.name}</span>
              <span className="text-xs text-muted-foreground">{size(f.size)}</span>
              <button type="button" className="cursor-pointer rounded p-1 text-muted-foreground hover:bg-muted hover:text-foreground" aria-label={`Remove ${f.name}`}
                onClick={() => onChange(files.filter((_, j) => j !== i))}><Trash2Icon className="size-4" aria-hidden="true" /></button>
            </li>
          ))}
        </ul>
      ) : null}
      <DropZone disabled={already + files.length >= MAX_FILES} onFiles={(picked) => {
        const problem = checkFiles(picked, already + files.length);
        if (problem) return toast.error(problem);
        onChange([...files, ...picked]);
      }} />
    </div>
  );
}

/** The attachments of a saved transaction: open, add and remove, as on Jurnal's pages. */
export default function Attachments({ ownerType, ownerId, initial, writable }: { ownerType: OwnerType; ownerId: string; initial: Attachment[]; writable: boolean }) {
  const [items, setItems] = useState(initial);
  const [busy, setBusy] = useState(false);

  async function refresh() {
    const res = await fetch(`/api/q/attachments.list?owner_type=${ownerType}&owner_id=${ownerId}`, { credentials: "same-origin" });
    if (res.ok) setItems(await res.json());
  }
  async function add(files: File[]) {
    const problem = checkFiles(files, items.length);
    if (problem) return toast.error(problem);
    setBusy(true);
    const done = await uploadFiles(ownerType, ownerId, files);
    setBusy(false);
    if (done) toast.success(done === 1 ? "File attached." : `${done} files attached.`);
    await refresh();
  }
  async function remove(item: Attachment) {
    const res = await fetch(`/api/files/${item.id}`, { method: "DELETE", credentials: "same-origin", headers: { "x-requested-with": "fin" } });
    if (res.ok) {
      setItems((current) => current.filter((x) => x.id !== item.id));
      toast.success(`${item.file_name} removed.`);
    } else toast.error("The file could not be removed.");
  }

  return (
    <div className="space-y-3">
      {items.length ? (
        <ul className="grid gap-2 sm:grid-cols-2">
          {items.map((item) => (
            <li key={item.id} className="flex items-center gap-2.5 rounded-lg border px-3 py-2 text-sm">
              <Icon mime={item.mime_type} />
              <a href={`/api/files/${item.id}`} target="_blank" rel="noopener" className="min-w-0 flex-1 truncate font-medium hover:underline">{item.file_name}</a>
              <span className="shrink-0 text-xs text-muted-foreground" title={item.original_bytes && item.original_bytes > item.size_bytes ? `Compressed from ${size(item.original_bytes)}` : undefined}>
                {size(item.size_bytes)}
                {item.original_bytes && item.original_bytes > item.size_bytes * 1.05 ? <span className="ml-1 text-positive">−{Math.round((1 - item.size_bytes / item.original_bytes) * 100)}%</span> : null}
              </span>
              {writable ? (
                <button type="button" className="cursor-pointer rounded p-1 text-muted-foreground hover:bg-muted hover:text-negative" aria-label={`Remove ${item.file_name}`} onClick={() => remove(item)}>
                  <Trash2Icon className="size-4" aria-hidden="true" />
                </button>
              ) : null}
            </li>
          ))}
        </ul>
      ) : (
        <p className="flex items-center gap-2 text-sm text-muted-foreground"><PaperclipIcon className="size-4" aria-hidden="true" />No attachments.</p>
      )}
      {writable && items.length < MAX_FILES ? <DropZone onFiles={add} busy={busy} disabled={busy} /> : null}
    </div>
  );
}
