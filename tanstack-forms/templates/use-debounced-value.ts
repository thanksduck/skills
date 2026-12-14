/*
 * TEMPLATE from the tanstack-forms skill.
 * Copy as-is. Used to debounce a value that feeds a TanStack Query key
 * when the lookup result must be *displayed* (not just validated).
 */
import { useEffect, useState } from "react";

/** Returns `value` once it has stopped changing for `delayMs`. */
export function useDebouncedValue<T>(value: T, delayMs = 400): T {
  const [debounced, setDebounced] = useState(value);
  useEffect(() => {
    const handle = setTimeout(() => setDebounced(value), delayMs);
    return () => clearTimeout(handle);
  }, [value, delayMs]);
  return debounced;
}
