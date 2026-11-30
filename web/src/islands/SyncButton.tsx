import { RefreshCwIcon } from "lucide-react";
import { useState } from "react";
import { toast } from "sonner";

import { reload, write } from "@/lib/client";
import { formatAmount } from "@/lib/format";
import type { SyncResult } from "@/lib/types";

/**
 * Pulls new and changed omnichannel orders into the ledger on demand. (The
 * server also does this on a timer.) The database handles a batch per call so
 * each request stays short; this loops until nothing is left.
 */
export default function SyncButton({ label }: { label?: string }) {
  const [running, setRunning] = useState(false);
  const [remaining, setRemaining] = useState<number | null>(null);

  async function run() {
    if (running) return;
    setRunning(true);
    const totals = { posted: 0, updated: 0, reversed: 0 };
    try {
      for (let round = 0; round < 400; round += 1) {
        const result = await write<SyncResult>("sync.run", { limit: 250 });
        if (!result.ok) {
          toast.error(result.error);
          return;
        }
        if (result.data.busy) {
          toast.info("A sync is already running from another session. Try again in a moment.");
          return;
        }
        totals.posted += result.data.posted;
        totals.updated += result.data.updated;
        totals.reversed += result.data.reversed;
        setRemaining(result.data.remaining);
        if (result.data.caught_up || result.data.remaining === 0) break;
      }
      const changed = totals.posted + totals.updated + totals.reversed;
      toast.success(
        changed === 0
          ? "Omnichannel sales are up to date."
          : `Sync complete: ${formatAmount(totals.posted)} posted, ${formatAmount(totals.updated)} updated, ${formatAmount(totals.reversed)} reversed.`,
      );
      if (changed > 0) await reload();
    } finally {
      setRunning(false);
      setRemaining(null);
    }
  }

  const text = running
    ? remaining && remaining > 0
      ? `Syncing… ${formatAmount(remaining)} left`
      : "Syncing…"
    : (label ?? "Sync omnichannel sales");

  return (
    <button
      type="button"
      onClick={run}
      disabled={running}
      className={label ? "btn btn-outline" : "btn btn-ghost btn-icon"}
      aria-label={label ? undefined : text}
      title={label ? undefined : text}
      aria-live="polite"
    >
      <RefreshCwIcon className={running ? "animate-spin" : undefined} aria-hidden />
      {label ? text : null}
    </button>
  );
}
