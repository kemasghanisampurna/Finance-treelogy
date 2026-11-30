import { PlusIcon, TagIcon } from "lucide-react";
import { useState } from "react";

import { Checkbox } from "@/components/ui/checkbox";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { reload, write } from "@/lib/client";

import { Spinner, useAction } from "./ui";

type TagOption = { id: string; name: string; is_active: boolean };

type Props = {
  documentId: string;
  /** Tags on the document now. */
  selected: { id: string; name: string }[];
  /** Every tag; archived ones are offered only while the document still carries them. */
  tags: TagOption[];
};

/**
 * The tags of one transaction (Farm 1, Website, …), as in Jurnal. Tags slice the
 * books without touching a journal line, so they can change at any time, also
 * in a closed period.
 */
export default function TagPicker({ documentId, selected, tags }: Props) {
  const [open, setOpen] = useState(false);
  const [picked, setPicked] = useState<Set<string>>(() => new Set(selected.map((t) => t.id)));
  const [fresh, setFresh] = useState("");
  const { pending, run } = useAction();
  const options = tags.filter((t) => t.is_active || selected.some((s) => s.id === t.id));

  const toggle = (id: string, on: boolean) =>
    setPicked((prev) => {
      const next = new Set(prev);
      if (on) next.add(id);
      else next.delete(id);
      return next;
    });

  const save = (ids: string[]) =>
    run(() => write("document.tags", { id: documentId, tag_ids: ids }), {
      success: "Tag disimpan.",
      onSuccess: () => {
        setOpen(false);
        void reload();
      },
    });

  const create = () => {
    const name = fresh.trim();
    if (!name) return;
    run(() => write<string>("tag.save", { name }), {
      onSuccess: (id) => save([...picked, id]),
    });
  };

  return (
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverTrigger asChild>
        <button type="button" className="btn btn-outline btn-sm" data-print="hide">
          <TagIcon aria-hidden="true" />
          {selected.length > 0 ? "Ubah tag" : "Tambah tag"}
        </button>
      </PopoverTrigger>
      <PopoverContent align="start" className="w-64 p-3">
        <p className="mb-2 text-xs font-medium text-muted-foreground">Tag transaksi</p>
        {options.length > 0 ? (
          <ul className="max-h-56 space-y-1 overflow-y-auto">
            {options.map((tag) => (
              <li key={tag.id}>
                <label className="flex cursor-pointer items-center gap-2 rounded-md px-1.5 py-1 hover:bg-muted">
                  <Checkbox checked={picked.has(tag.id)} onCheckedChange={(on) => toggle(tag.id, on === true)} />
                  <span className="truncate">{tag.name}</span>
                  {!tag.is_active ? <span className="ml-auto text-xs text-muted-foreground">arsip</span> : null}
                </label>
              </li>
            ))}
          </ul>
        ) : (
          <p className="text-muted-foreground">Belum ada tag. Buat yang pertama di bawah.</p>
        )}
        <form
          className="mt-3 flex gap-1.5 border-t pt-3"
          onSubmit={(event) => {
            event.preventDefault();
            create();
          }}
        >
          <input
            className="field h-8 min-w-0 flex-1"
            value={fresh}
            maxLength={60}
            placeholder="Tag baru, mis. Farm 1"
            aria-label="Nama tag baru"
            onChange={(event) => setFresh(event.target.value)}
          />
          <button type="submit" className="btn btn-outline btn-sm" disabled={pending || !fresh.trim()} aria-label="Buat dan pasang tag">
            <PlusIcon aria-hidden="true" />
          </button>
        </form>
        <div className="mt-3 flex justify-end gap-2">
          <button type="button" className="btn btn-ghost btn-sm" onClick={() => setOpen(false)}>Batal</button>
          <button type="button" className="btn btn-primary btn-sm" disabled={pending} onClick={() => save([...picked])}>
            {pending ? <Spinner /> : null}Simpan
          </button>
        </div>
      </PopoverContent>
    </Popover>
  );
}
