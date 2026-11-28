
import { useEffect, useLayoutEffect, useRef, useState } from "react";

import { Input } from "@/components/ui/input";
import { formatAmount, parseAmount } from "@/lib/format";
import { cn } from "@/lib/utils";

/**
 * Money field. Shows grouped thousands at rest and the raw number while the
 * person types, and accepts "1.250.000", "1250000" or "1.250.000,50".
 */
export function MoneyInput({
  value, onChange, className, allowNegative, placeholder = "0", ...props
}: Omit<React.ComponentProps<"input">, "value" | "onChange" | "type"> & {
  value: number;
  onChange: (value: number) => void;
  allowNegative?: boolean;
}) {
  const [focused, setFocused] = useState(false);
  const [draft, setDraft] = useState("");
  const input = useRef<HTMLInputElement>(null);

  useEffect(() => {
    if (!focused) setDraft(value ? formatAmount(value) : "");
  }, [value, focused]);

  // Select the raw number as soon as it is on screen, in the same frame as the
  // focus. Doing it a frame later would select again over the first keystrokes
  // of a fast typist or a paste.
  useLayoutEffect(() => {
    if (focused) input.current?.select();
  }, [focused]);

  return (
    <Input
      {...props}
      type="text"
      inputMode="decimal"
      autoComplete="off"
      placeholder={placeholder}
      value={draft}
      ref={input}
      onFocus={(event) => {
        setDraft(value ? String(value).replace(".", ",") : "");
        setFocused(true);
        props.onFocus?.(event);
      }}
      onChange={(event) => {
        const text = event.target.value;
        setDraft(text);
        const parsed = parseAmount(text);
        onChange(allowNegative ? parsed : Math.abs(parsed));
      }}
      onBlur={(event) => {
        setFocused(false);
        props.onBlur?.(event);
      }}
      className={cn("num text-right", className)}
    />
  );
}

/** Plain decimal field for quantities and percentages. */
export function NumberInput({
  value, onChange, className, min = 0, max, ...props
}: Omit<React.ComponentProps<"input">, "value" | "onChange" | "type" | "min" | "max"> & {
  value: number;
  onChange: (value: number) => void;
  min?: number;
  max?: number;
}) {
  const [draft, setDraft] = useState(value ? String(value).replace(".", ",") : "");
  const [focused, setFocused] = useState(false);
  const input = useRef<HTMLInputElement>(null);

  useEffect(() => {
    if (!focused) setDraft(value ? String(value).replace(".", ",") : "");
  }, [value, focused]);

  useLayoutEffect(() => {
    if (focused) input.current?.select();
  }, [focused]);

  return (
    <Input
      {...props}
      type="text"
      inputMode="decimal"
      autoComplete="off"
      value={draft}
      ref={input}
      onFocus={() => setFocused(true)}
      onChange={(event) => {
        setDraft(event.target.value);
        let parsed = parseAmount(event.target.value);
        if (parsed < min) parsed = min;
        if (max !== undefined && parsed > max) parsed = max;
        onChange(parsed);
      }}
      onBlur={() => setFocused(false)}
      className={cn("num text-right", className)}
    />
  );
}
