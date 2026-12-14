/*
 * TEMPLATE from the tanstack-forms skill.
 * ADAPT before use:
 *  - authInput / authLabel / authPrimaryBtn -> the project's own input, label and
 *    primary-button class strings (or its Input/Label/Button components).
 *  - AmountInput -> the project's money input, or delete AmountField if the app
 *    has no amounts.
 *  - '@/_definitions' -> wherever you put form-fields.z.ts (firstError).
 *  - Keep: the contexts, useFieldMessage, aria wiring, SubmitButton subscription.
 */
import { createFormHook, createFormHookContexts } from "@tanstack/react-form";
import { Eye, EyeOff, Loader2 } from "lucide-react";
import {
  type InputHTMLAttributes,
  type ReactNode,
  useId,
  useState,
} from "react";
import { firstError } from "@/_definitions";
import {
  authInput,
  authLabel,
  authPrimaryBtn,
} from "@/components/auth/auth-ui";
import { AmountInput } from "@/components/wallet/wallet-ui";
import { cn } from "@/lib/utils";

/*
 * App-wide TanStack Form setup. `useAppForm` is `useForm` with the field
 * components below pre-bound, so a form only wires names + validators:
 *
 *   <form.AppField name="firstName" validators={{ onChange: zRequiredName }}>
 *     {(f) => <f.TextField label="First name" />}
 *   </form.AppField>
 *
 * Each field component subscribes to its own field only, so typing in one
 * input never re-renders its siblings or the page around the form.
 */

export const { fieldContext, formContext, useFieldContext, useFormContext } =
  createFormHookContexts();

/** Error text appears once the user has touched the field (or submitted). */
function useFieldMessage() {
  const field = useFieldContext<unknown>();
  const { isTouched, errors } = field.state.meta;
  const submitted = field.form.state.submissionAttempts > 0;
  return isTouched || submitted ? firstError(errors) : null;
}

type TextFieldProps = Omit<
  InputHTMLAttributes<HTMLInputElement>,
  "value" | "onChange" | "onBlur" | "name" | "id"
> & {
  label: ReactNode;
  hint?: ReactNode;
  /** normalise raw input before it is stored, e.g. uppercase / digits only */
  transform?: (value: string) => string;
  /** rendered inside the input on the right (e.g. a toggle button) */
  endAdornment?: ReactNode;
  inputClassName?: string;
};

function TextField({
  label,
  hint,
  transform,
  endAdornment,
  className,
  inputClassName,
  ...inputProps
}: TextFieldProps) {
  const field = useFieldContext<string>();
  const error = useFieldMessage();
  const id = useId();
  const msgId = `${id}-msg`;

  return (
    <div className={cn("space-y-1.5", className)}>
      <label htmlFor={id} className={authLabel}>
        {label}
      </label>
      <div className="relative">
        <input
          {...inputProps}
          id={id}
          name={field.name}
          value={field.state.value}
          onChange={(e) =>
            field.handleChange(
              transform ? transform(e.target.value) : e.target.value,
            )
          }
          onBlur={field.handleBlur}
          aria-invalid={!!error}
          aria-describedby={error || hint ? msgId : undefined}
          className={cn(
            authInput,
            error && "border-gp-red focus:border-gp-red focus:ring-gp-red/10",
            endAdornment && "pr-12",
            inputClassName,
          )}
        />
        {endAdornment && (
          <div className="absolute right-3 top-1/2 -translate-y-1/2">
            {endAdornment}
          </div>
        )}
      </div>
      {error ? (
        <p
          id={msgId}
          role="alert"
          className="text-xs font-semibold text-gp-red"
        >
          {error}
        </p>
      ) : (
        hint && (
          <div id={msgId} className="text-xs font-semibold text-gp-muted">
            {hint}
          </div>
        )
      )}
    </div>
  );
}

/** Password input with its own show/hide toggle. */
function PasswordField(
  props: Omit<TextFieldProps, "type" | "endAdornment"> & {
    visible?: boolean;
    onToggleVisible?: () => void;
  },
) {
  const { visible: controlled, onToggleVisible, ...rest } = props;
  const [own, setOwn] = useState(false);
  const visible = controlled ?? own;
  return (
    <TextField
      {...rest}
      type={visible ? "text" : "password"}
      endAdornment={
        <button
          type="button"
          onClick={onToggleVisible ?? (() => setOwn((v) => !v))}
          aria-label={visible ? "Hide password" : "Show password"}
          aria-pressed={visible}
          className="cursor-pointer rounded-full p-2 text-gp-muted"
        >
          {visible ? <EyeOff className="size-4" /> : <Eye className="size-4" />}
        </button>
      }
    />
  );
}

type Chip = { label: string; onClick: () => void; disabled?: boolean };

/** Dollar amount input bound to a string field holding "12.34". */
function AmountField({
  label,
  hint,
  chips,
}: {
  label?: string;
  hint?: ReactNode;
  /** receives the field setter so chips can fill the amount */
  chips?: (set: (value: string) => void) => Chip[];
}) {
  const field = useFieldContext<string>();
  // amount errors (over balance, under minimum) show while typing
  const error = firstError(field.state.meta.errors);
  return (
    <AmountInput
      label={label}
      name={field.name}
      value={field.state.value}
      onChange={field.handleChange}
      onBlur={field.handleBlur}
      error={error}
      hint={hint}
      chips={chips?.(field.handleChange)}
    />
  );
}

/** Submit button that tracks the form's own submitting / valid state. */
function SubmitButton({
  children,
  pendingLabel,
  disabled,
  className = authPrimaryBtn,
}: {
  children: ReactNode;
  pendingLabel?: ReactNode;
  disabled?: boolean;
  className?: string;
}) {
  const form = useFormContext();
  return (
    <form.Subscribe selector={(s) => [s.canSubmit, s.isSubmitting] as const}>
      {([canSubmit, isSubmitting]) => (
        <button
          type="submit"
          disabled={disabled || !canSubmit || isSubmitting}
          aria-busy={isSubmitting}
          className={className}
        >
          {isSubmitting ? (
            <>
              <Loader2 className="size-4 animate-spin" />
              {pendingLabel ?? children}
            </>
          ) : (
            children
          )}
        </button>
      )}
    </form.Subscribe>
  );
}

export const { useAppForm, withForm } = createFormHook({
  fieldContext,
  formContext,
  fieldComponents: { TextField, PasswordField, AmountField },
  formComponents: { SubmitButton },
});
