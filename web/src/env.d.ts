/// <reference types="astro/client" />

declare namespace App {
  interface Locals {
    /** The signed-in finance member. Present on every page behind the gate. */
    me: import("@/lib/types").Me;
    /** Cookie header to send to the API for this request (already refreshed if needed). */
    cookie: string;
  }
}
