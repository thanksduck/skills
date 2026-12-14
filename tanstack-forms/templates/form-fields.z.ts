/*
 * TEMPLATE from the tanstack-forms skill.
 * ADAPT before use: keep the helpers (inputToCents, zAmountInput,
 * firstError); replace the ID / address / name rules with the app's real
 * identifier formats. Put it next to the project's other Zod schemas.
 */
import { z } from "zod";

// Reusable input-level schemas for client forms. They validate what the user
// typed (strings); the request payload is still validated by the API.

export const USER_ID_REGEX = /^[1-9]\d{6}$/;
export const ADDRESS_REGEX = /^0x[a-fA-F0-9]{40}$/;

export const zUserIdInput = z
  .string()
  .regex(USER_ID_REGEX, "Member IDs are 7 digits.");

export const zAddressInput = z
  .string()
  .regex(
    ADDRESS_REGEX,
    "Wallet addresses start with 0x and are 42 characters.",
  );

export const zNewPassword = z
  .string()
  .min(8, "At least 8 characters.")
  .max(128, "At most 128 characters.");

export const zPersonName = z.string().trim().max(100, "Too long.");
export const zRequiredName = zPersonName.min(1, "First name is required.");

/** "12.34" -> 1234 */
export function inputToCents(value: string) {
  const n = Number(value);
  return Number.isFinite(n) ? Math.round(n * 100) : 0;
}

/**
 * A dollar-amount text input checked against cents bounds. Empty input is
 * valid here (no error shown while the field is blank); callers gate submit
 * on `inputToCents(value) >= min`.
 */
export function zAmountInput(bounds: {
  min?: number;
  minMessage?: string;
  max?: number;
  maxMessage?: string;
}) {
  return z.string().superRefine((value, ctx) => {
    const cents = inputToCents(value);
    if (cents === 0) return;
    if (bounds.max !== undefined && cents > bounds.max)
      ctx.addIssue({
        code: "custom",
        message: bounds.maxMessage ?? "Amount is too large",
      });
    else if (bounds.min !== undefined && cents < bounds.min)
      ctx.addIssue({
        code: "custom",
        message: bounds.minMessage ?? "Amount is too small",
      });
  });
}

/** First error message of a TanStack Form field, whatever produced it. */
export function firstError(errors: readonly unknown[]): string | null {
  const e = errors[0];
  if (!e) return null;
  if (typeof e === "string") return e;
  return (e as { message?: string }).message ?? String(e);
}

export const TX_HASH_REGEX = /^0x[a-fA-F0-9]{64}$/;
export const zTxHashInput = z
  .string()
  .trim()
  .regex(TX_HASH_REGEX, "A transaction hash is 0x + 64 hex characters.");
