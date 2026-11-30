import { ChevronDownIcon, TagIcon, XIcon } from "lucide-react";

import { Checkbox } from "@/components/ui/checkbox";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";

export type TagOption = { id: string; name: string; is_active: boolean };

/** Pick any number of tags; the chips show what is picked and remove with one click. */
export default function TagSelect({ id, tags, value, onChange }: { id: string; tags: TagOption[]; value: string[]; onChange: (ids: string[]) => void }) {
  const options = tags.filter((t) => t.is_active || value.includes(t.id));
  const chosen = options.filter((t) => value.includes(t.id));
  const toggle = (tagId: string, on: boolean) => onChange(on ? [...value, tagId] : value.filter((v) => v !== tagId));
  return (
    <div className="flex min-h-9 flex-wrap items-center gap-1.5">
      {chosen.map((tag) => (
        <span key={tag.id} className="inline-flex items-center gap-1 rounded-md bg-muted py-0.5 pr-1 pl-2 text-sm">
          {tag.name}
          <button type="button" className="cursor-pointer rounded p-0.5 text-muted-foreground hover:bg-background hover:text-foreground" aria-label={`Remove tag ${tag.name}`} onClick={() => toggle(tag.id, false)}>
            <XIcon className="size-3.5" aria-hidden="true" />
          </button>
        </span>
      ))}
      <Popover>
        <PopoverTrigger asChild>
          <button id={id} type="button" className="btn btn-outline btn-sm" disabled={options.length === 0}>
            <TagIcon aria-hidden="true" />{chosen.length ? "Change" : options.length ? "Add tags" : "No tags yet"}<ChevronDownIcon aria-hidden="true" />
          </button>
        </PopoverTrigger>
        <PopoverContent align="start" className="w-64 p-2">
          <ul className="max-h-64 space-y-0.5 overflow-y-auto">
            {options.map((tag) => (
              <li key={tag.id}>
                <label className="flex cursor-pointer items-center gap-2 rounded-md px-2 py-1.5 hover:bg-muted">
                  <Checkbox checked={value.includes(tag.id)} onCheckedChange={(on) => toggle(tag.id, on === true)} />
                  <span className="truncate">{tag.name}</span>
                </label>
              </li>
            ))}
          </ul>
        </PopoverContent>
      </Popover>
    </div>
  );
}
