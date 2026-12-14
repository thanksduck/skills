/*
 * EXAMPLE from the tanstack-forms skill: domain-specific field components for
 * one very large settings form split into sections with `withForm`. Register
 * them in that form's own createFormHook (fieldComponents) - see SKILL.md.
 */
import { createFormHookContexts } from "@tanstack/react-form";
import { type ReactNode, useId } from "react";
import { firstError } from "@/_definitions";
import { cn } from "@/lib/utils";

/*
 * Field components for the system-config form, in its glass styling. Each
 * reads only its own field via context, so editing one setting re-renders
 * just that control - not the other sections of this very large form.
 */

export const { fieldContext, formContext, useFieldContext, useFormContext } =
  createFormHookContexts();

const inputClass =
  "w-full px-4 py-2.5 rounded-xl border border-[var(--glass-border)] bg-[var(--background)]/60 text-black text-sm font-semibold focus:outline-none focus:border-cyan-500/50 transition-colors aria-[invalid=true]:border-red-400";
const labelClass =
  "text-xs font-black text-slate-400 uppercase tracking-wider block mb-1";

function ConfigError({ id, errors }: { id: string; errors: unknown[] }) {
  const message = firstError(errors);
  return message ? (
    <p
      id={id}
      role="alert"
      className="text-destructive text-xs font-semibold mt-1"
    >
      {message}
    </p>
  ) : null;
}

/** Number (or date) input with an optional unit suffix and a hint line;
 * `hint` may be a function of the current value (e.g. "= 2.5%"). */
export function ConfigNumberField({
  label,
  unit,
  hint,
  className,
  type = "number",
  step,
  min,
}: {
  label: ReactNode;
  unit?: string;
  hint?: ReactNode | ((value: string) => ReactNode);
  className?: string;
  type?: "number" | "date" | "text";
  step?: string | number;
  min?: string | number;
}) {
  const field = useFieldContext<string>();
  const id = useId();
  const errors = field.state.meta.errors;
  const hintNode = typeof hint === "function" ? hint(field.state.value) : hint;
  return (
    <div className={className}>
      <label htmlFor={id} className={labelClass}>
        {label}
      </label>
      <div className="relative">
        <input
          id={id}
          name={field.name}
          type={type}
          step={step}
          min={min}
          inputMode={type === "number" ? "decimal" : undefined}
          value={field.state.value}
          onBlur={field.handleBlur}
          onChange={(e) => field.handleChange(e.target.value)}
          aria-invalid={errors.length > 0}
          aria-describedby={`${id}-hint ${id}-err`}
          className={cn(inputClass, unit && "pr-14")}
        />
        {unit && (
          <span className="absolute right-3 top-1/2 -translate-y-1/2 text-[10px] font-bold text-slate-400 uppercase">
            {unit}
          </span>
        )}
      </div>
      {hintNode ? (
        <p id={`${id}-hint`} className="text-[10px] text-slate-500 mt-1">
          {hintNode}
        </p>
      ) : null}
      <ConfigError id={`${id}-err`} errors={errors} />
    </div>
  );
}

export function ConfigTextAreaField({
  label,
  rows = 2,
  className,
  placeholder,
}: {
  label: ReactNode;
  rows?: number;
  className?: string;
  placeholder?: string;
}) {
  const field = useFieldContext<string>();
  const id = useId();
  return (
    <div className={className}>
      <label htmlFor={id} className={labelClass}>
        {label}
      </label>
      <textarea
        id={id}
        name={field.name}
        rows={rows}
        placeholder={placeholder}
        value={field.state.value}
        onBlur={field.handleBlur}
        onChange={(e) => field.handleChange(e.target.value)}
        aria-invalid={field.state.meta.errors.length > 0}
        aria-describedby={`${id}-err`}
        className={cn(inputClass, "resize-y")}
      />
      <ConfigError id={`${id}-err`} errors={field.state.meta.errors} />
    </div>
  );
}

/** On/off row: title + description, checkbox on the right. */
export function ConfigToggleField({
  label,
  description,
  className,
}: {
  label: ReactNode;
  description?: ReactNode;
  className?: string;
}) {
  const field = useFieldContext<boolean>();
  const id = useId();
  return (
    <label
      htmlFor={id}
      className={cn(
        "flex items-center justify-between px-4 py-3 rounded-xl border border-[var(--glass-border)] bg-[var(--background)]/40 cursor-pointer hover:border-cyan-500/20 transition-all",
        className,
      )}
    >
      <span>
        <span className="block text-sm font-semibold text-black">{label}</span>
        {description && (
          <span className="block text-[10px] text-slate-500 mt-0.5">
            {description}
          </span>
        )}
      </span>
      <input
        id={id}
        name={field.name}
        type="checkbox"
        role="switch"
        aria-checked={field.state.value}
        checked={field.state.value}
        onChange={(e) => field.handleChange(e.target.checked)}
        className="size-5 accent-cyan-500 cursor-pointer shrink-0 ml-4"
      />
    </label>
  );
}
