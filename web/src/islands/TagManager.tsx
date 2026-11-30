import { useState } from "react";

import { reload, write } from "@/lib/client";
import type { Tag } from "@/lib/types";

import { Spinner, useAction } from "./ui";

type Props = { tags: Tag[]; writable: boolean };

/** The tag list of Daftar Lain: add, rename, archive or restore, and delete a tag nobody uses. */
export default function TagManager({ tags, writable }: Props) {
  const [name, setName] = useState("");
  const [editing, setEditing] = useState<string | null>(null);
  const [draft, setDraft] = useState("");
  const { pending, run } = useAction();
  const done = (message: string) => ({ success: message, onSuccess: () => void reload() });

  const add = () => {
    const value = name.trim();
    if (!value) return;
    run(() => write("tag.save", { name: value }), { ...done(`Tag "${value}" dibuat.`), onSuccess: () => { setName(""); void reload(); } });
  };

  return (
    <div>
      {writable ? (
        <form
          className="flex gap-2 border-b p-4"
          onSubmit={(event) => {
            event.preventDefault();
            add();
          }}
        >
          <input className="field w-full max-w-xs" value={name} maxLength={60} placeholder="Nama tag, mis. Farm 1" aria-label="Nama tag baru" onChange={(e) => setName(e.target.value)} />
          <button type="submit" className="btn btn-primary" disabled={pending || !name.trim()}>{pending ? <Spinner /> : null}Tambah tag</button>
        </form>
      ) : null}
      {tags.length === 0 ? (
        <p className="p-8 text-center text-muted-foreground">Belum ada tag. Tag dipakai untuk memilah transaksi per lokasi atau lini usaha, misalnya Farm 1, Farm 2, Website.</p>
      ) : (
        <table className="tbl">
          <thead><tr><th>Tag</th><th className="right">Transaksi</th><th>Status</th><th><span className="sr-only">Tindakan</span></th></tr></thead>
          <tbody>
            {tags.map((tag) => (
              <tr key={tag.id} className={tag.is_active ? undefined : "text-muted-foreground"}>
                <td>
                  {editing === tag.id ? (
                    <form
                      className="flex gap-1.5"
                      onSubmit={(event) => {
                        event.preventDefault();
                        run(() => write("tag.save", { id: tag.id, name: draft.trim(), is_active: tag.is_active }), done("Tag diubah."));
                        setEditing(null);
                      }}
                    >
                      <input className="field h-8 w-48" value={draft} maxLength={60} aria-label="Nama tag" autoFocus onChange={(e) => setDraft(e.target.value)} />
                      <button type="submit" className="btn btn-outline btn-sm" disabled={!draft.trim()}>Simpan</button>
                      <button type="button" className="btn btn-ghost btn-sm" onClick={() => setEditing(null)}>Batal</button>
                    </form>
                  ) : (
                    tag.name
                  )}
                </td>
                <td className="right num">
                  {tag.documents > 0 ? <a className="rowlink" href={`/daftar-lain/transaksi?tag=${tag.id}`}>{tag.documents}</a> : "–"}
                </td>
                <td>{tag.is_active ? "Aktif" : "Diarsipkan"}</td>
                <td className="right whitespace-nowrap">
                  {writable && editing !== tag.id ? (
                    <span className="inline-flex gap-1">
                      <button type="button" className="btn btn-ghost btn-sm" onClick={() => { setEditing(tag.id); setDraft(tag.name); }}>Ubah</button>
                      <button
                        type="button"
                        className="btn btn-ghost btn-sm"
                        disabled={pending}
                        onClick={() => run(() => write("tag.save", { id: tag.id, name: tag.name, is_active: !tag.is_active }), done(tag.is_active ? "Tag diarsipkan." : "Tag diaktifkan lagi."))}
                      >
                        {tag.is_active ? "Arsipkan" : "Aktifkan"}
                      </button>
                      {tag.documents === 0 ? (
                        <button type="button" className="btn btn-ghost btn-sm" disabled={pending} onClick={() => run(() => write("tag.delete", { id: tag.id }), done("Tag dihapus."))}>
                          Hapus
                        </button>
                      ) : null}
                    </span>
                  ) : null}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  );
}
