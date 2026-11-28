import { toast } from "sonner";

import { go, reload, write } from "@/lib/client";

import { ConfirmAction } from "./ui";

type Props = {
  /** Write operation to run, e.g. "document.void". */
  op: string;
  /** Its arguments. When `withReason` is set, the typed reason is added as `reason`. */
  args: Record<string, unknown>;
  label: string;
  title: string;
  description: string;
  confirmLabel?: string;
  /** Ask for a reason that ends up in the audit trail. */
  withReason?: boolean;
  success?: string;
  /** Where to go afterwards; the current page is refreshed when omitted. */
  href?: string;
  variant?: "danger" | "outline" | "ghost";
  size?: "sm" | "default";
};

/**
 * A button for anything that should not happen by accident (void, delete):
 * asks first, runs one API write, then refreshes the page or moves on.
 */
export default function ConfirmButton({
  op, args, label, title, description, confirmLabel, withReason, success, href, variant = "danger", size = "default",
}: Props) {
  return (
    <ConfirmAction
      title={title}
      description={description}
      confirmLabel={confirmLabel ?? label}
      withReason={withReason}
      destructive={variant === "danger"}
      action={(reason) => write(op, withReason ? { ...args, reason } : args)}
      onDone={() => {
        if (success) toast.success(success);
        void (href ? go(href) : reload());
      }}
    >
      <button type="button" className={`btn btn-${variant} ${size === "sm" ? "btn-sm" : ""}`}>
        {label}
      </button>
    </ConfirmAction>
  );
}
