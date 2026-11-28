import { CircleCheckIcon, InfoIcon, OctagonXIcon, TriangleAlertIcon } from "lucide-react";
import { Toaster as Sonner } from "sonner";

/** The one toast outlet. Any island can call `toast()` and it shows up here. */
export default function Toaster() {
  return (
    <Sonner
      position="top-right"
      richColors
      closeButton
      theme={typeof document !== "undefined" && document.documentElement.classList.contains("dark") ? "dark" : "light"}
      icons={{
        success: <CircleCheckIcon className="size-4" />,
        info: <InfoIcon className="size-4" />,
        warning: <TriangleAlertIcon className="size-4" />,
        error: <OctagonXIcon className="size-4" />,
      }}
      toastOptions={{ classNames: { toast: "font-sans" } }}
    />
  );
}
