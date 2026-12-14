/*
 * TEMPLATE from the tanstack-forms skill.
 * ADAPT before use (only for apps with a separate admin/back-office area):
 *  - StepUpVerifier / UserLookupField -> the project's own admin-only controls, or
 *    drop those field components.
 *  - Reuses fieldContext/formContext from app-form.tsx so both hooks share types.
 *  - Lives in its own module so user-facing bundles never import admin code.
 */
import { createFormHook } from "@tanstack/react-form";
import { type InputHTMLAttributes, type ReactNode, useId } from "react";
import { firstError } from "@/_definitions";
import {
  fieldContext,
  formContext,
  useFieldContext,
  useFormContext,
} from "@/components/forms/app-form";
import { cn } from "@/lib/utils";
import { type StepUpVerification, StepUpVerifier } from "./step-up-verifier";
import { UserLookupField } from "./user-lookup-field";

/*
 * `useAdminForm` - the admin panel's TanStack Form hook. Same contexts as
 * the user-facing `useAppForm`, but bound to the admin look and to admin-only
 * controls (step-up verification, user lookup), kept in their own module so
 * user pages never pull in the webauthn / lookup code.
 */

export const adminInputClassName =
  "w-full px-4 py-2.5 rounded-xl border border-slate-200 bg-slate-50 text-slate-900 text-sm font-semibold placeholder-slate-400 outline-none focus:bg-white focus:border-indigo-500 focus:ring-1 focus:ring-indigo-500 transition-all duration-300";
export const adminLabelClassName =
  "text-[10px] sm:text-xs font-black text-slate-500 uppercase tracking-widest block mb-1.5";

export function AdminFieldError({
  id,
  errors,
}: {
  id?: string;
  errors: readonly unknown[];
}) {
  const message = firstError(errors);
  return message ? (
    <p
      id={id}
      role="alert"
      className="mt-1 text-xs font-semibold text-destructive"
    >
      {message}
    </p>
  ) : null;
}

function AdminTextField({
  label,
  className,
  inputClassName,
  ...inputProps
}: Omit<
  InputHTMLAttributes<HTMLInputElement>,
  "value" | "onChange" | "onBlur" | "name" | "id"
> & { label: ReactNode; inputClassName?: string }) {
  const field = useFieldContext<string>();
  const id = useId();
  const invalid = !field.state.meta.isValid;
  return (
    <div className={className}>
      <label className={adminLabelClassName} htmlFor={id}>
        {label}
      </label>
      <input
        type="text"
        {...inputProps}
        id={id}
        name={field.name}
        value={field.state.value}
        onChange={(e) => field.handleChange(e.target.value)}
        onBlur={field.handleBlur}
        aria-invalid={invalid}
        aria-describedby={invalid ? `${id}-err` : undefined}
        className={cn(
          adminInputClassName,
          invalid && "border-red-300",
          inputClassName,
        )}
      />
      <AdminFieldError id={`${id}-err`} errors={field.state.meta.errors} />
    </div>
  );
}

function StepUpField({
  label = "Admin Verification",
  submitOnVerify = false,
}: {
  label?: string;
  /** submit the form the moment a passkey is verified - only for forms
   * with a single action (see StepUpVerifier's `onVerified`) */
  submitOnVerify?: boolean;
}) {
  const field = useFieldContext<StepUpVerification>();
  return (
    <fieldset>
      <legend className={label ? adminLabelClassName : "sr-only"}>
        {label || "Admin Verification"}
      </legend>
      <StepUpVerifier
        value={field.state.value}
        onChange={field.handleChange}
        onVerified={
          submitOnVerify
            ? (value) => {
                // the form store updates synchronously, so submit sees it
                field.handleChange(value);
                field.form.handleSubmit();
              }
            : undefined
        }
      />
      <AdminFieldError errors={field.state.meta.errors} />
    </fieldset>
  );
}

export type SegmentOption<T extends string> = {
  value: T;
  label: ReactNode;
  /** classes for the selected state, e.g. green for "add", red for "remove" */
  activeClassName?: string;
};

/** Segmented single-choice control (wallet type, add/remove, status…). */
function SegmentedField<T extends string>({
  label,
  options,
  className,
}: {
  label: ReactNode;
  options: readonly SegmentOption<T>[];
  className?: string;
}) {
  const field = useFieldContext<T>();
  return (
    <fieldset className={className}>
      <legend className={adminLabelClassName}>{label}</legend>
      <div
        className="grid p-1 gap-1 rounded-xl border border-slate-200 bg-slate-100"
        style={{ gridTemplateColumns: `repeat(${options.length}, 1fr)` }}
      >
        {options.map((opt) => {
          const selected = field.state.value === opt.value;
          return (
            <button
              key={opt.value}
              type="button"
              aria-pressed={selected}
              onClick={() => field.handleChange(opt.value)}
              className={cn(
                "py-2 px-1 rounded-lg text-[10px] sm:text-xs font-black uppercase tracking-wider transition-all duration-300 cursor-pointer",
                selected
                  ? (opt.activeClassName ??
                      "bg-white text-indigo-700 border border-slate-150 shadow-sm")
                  : "text-slate-500 hover:text-slate-900 hover:bg-white/50",
              )}
            >
              {opt.label}
            </button>
          );
        })}
      </div>
      <AdminFieldError errors={field.state.meta.errors} />
    </fieldset>
  );
}

function UserLookupFormField(
  props: Omit<Parameters<typeof UserLookupField>[0], "value" | "onChange">,
) {
  const field = useFieldContext<string>();
  return (
    <div>
      <UserLookupField
        {...props}
        value={field.state.value}
        onChange={field.handleChange}
      />
      <AdminFieldError errors={field.state.meta.errors} />
    </div>
  );
}

/** Labelled checkbox with a description line underneath. */
function CheckboxField({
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
        "flex items-start gap-3 p-3 rounded-xl border border-slate-200 bg-slate-50 cursor-pointer",
        className,
      )}
    >
      <input
        id={id}
        name={field.name}
        type="checkbox"
        checked={field.state.value}
        onChange={(e) => field.handleChange(e.target.checked)}
        onBlur={field.handleBlur}
        className="mt-0.5 size-4 accent-indigo-600"
      />
      <span className="text-xs sm:text-sm font-semibold text-slate-700">
        {label}
        {description && (
          <span className="block text-[11px] font-medium text-slate-500">
            {description}
          </span>
        )}
      </span>
    </label>
  );
}

/** Form-level (cross-field / payload) error, e.g. from validators.onSubmit. */
function AdminFormError({ className }: { className?: string }) {
  const form = useFormContext();
  return (
    <form.Subscribe selector={(s) => firstError(s.errors)}>
      {(message) =>
        message ? (
          <p
            role="alert"
            className={cn("text-sm font-semibold text-destructive", className)}
          >
            {message}
          </p>
        ) : null
      }
    </form.Subscribe>
  );
}

function AdminSubmitButton({
  children,
  pendingLabel,
  disabled,
  className,
}: {
  children: ReactNode;
  pendingLabel: ReactNode;
  disabled?: boolean;
  className: string;
}) {
  const form = useFormContext();
  return (
    <form.Subscribe selector={(s) => s.isSubmitting}>
      {(isSubmitting) => (
        <button
          type="submit"
          disabled={disabled || isSubmitting}
          aria-busy={isSubmitting}
          className={className}
        >
          {isSubmitting ? pendingLabel : children}
        </button>
      )}
    </form.Subscribe>
  );
}

export const { useAppForm: useAdminForm, withForm: withAdminForm } =
  createFormHook({
    fieldContext,
    formContext,
    fieldComponents: {
      AdminTextField,
      CheckboxField,
      SegmentedField,
      StepUpField,
      UserLookupField: UserLookupFormField,
    },
    formComponents: { AdminSubmitButton, AdminFormError },
  });
