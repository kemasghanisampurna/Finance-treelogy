import type { Role } from "./types";

/** Mirrors the role checks in the database functions; the database is the authority. */
export const canWrite = (role: Role) => role !== "viewer";
export const canAdmin = (role: Role) => role === "owner" || role === "admin";
export const isOwner = (role: Role) => role === "owner";
