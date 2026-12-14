---
name: tanstack-forms
description: Build or refactor React forms the performant way — TanStack Form (typed form/field APIs, granular subscriptions) + Zod validators (sync and debounced async) + TanStack Query for lookups, with a shared `createFormHook` setup of accessible, product-specific field components; Zustand only for state shared across routes. Use whenever creating ANY new form, input group, settings panel, wizard step or admin action panel in a React/TypeScript app; when asked to "optimize forms", "too many useState", "use tanstack form", "add validation", "make the form performant/accessible"; or when auditing/migrating an app's existing forms. Default for every form from now on, in any project.
---

# TanStack Form + Zod forms

The standard for every form in every React + TypeScript app. One `useState`
per input re-renders the whole page on each keystroke, scatters validation
across `if`s in submit handlers, and grows hand-rolled `loading` / `error` /
debounce flags. The fix is structural:

| Concern | Use | Not |
|---|---|---|
| Field values, touched/dirty, errors, submitting | **TanStack Form** (`useForm` / `useAppForm`) | `useState` per input, `submitting` flags |
| Validation rules | **Zod** schemas passed straight to `validators` (Standard Schema) | `if (!x) throw` in `mutationFn`, regexes inline in JSX |
| Remote checks (does this ID/code exist?) | **async validator** + `onChangeAsyncDebounceMs`, result cached via **TanStack Query** `fetchQuery` | `setTimeout` + `useEffect` + 3 `useState`s |
| Server calls | **TanStack Query** `useMutation`, awaited from `onSubmit` | ad-hoc `try/finally setBusy(false)` |
| State shared across routes/components (multi-page wizard, cart) | **Zustand** store | prop-drilling form state / context soup |
| Purely visual toggles (show password, which tab, sheet open) | plain `useState` | putting them in the form |

**Zustand is the exception, not the default.** A single form, however big,
belongs in TanStack Form. Reach for Zustand only when *different routes or
distant components* must read/write the same in-progress values.

## 0. First: inspect the project

1. `package.json`: is `@tanstack/react-form` (v1+), `zod` (v3.24+/v4 — Standard
   Schema), `@tanstack/react-query` present? Install what is missing with the
   project's package manager. React Compiler on/off doesn't change this guide.
2. Is there already a shared form hook? `grep -rn "createFormHook" src`. If yes,
   extend it — never create a second one for the same area.
3. Find the design primitives (input/label/button classes or components,
   error colour, money input). The field components must look native to the app.
4. Find where Zod schemas live (e.g. `_definitions/`, `schemas/`, `lib/validations`).

## 1. One-time setup per app (copy from `templates/`)

Copy and **adapt** (each file's header says what to swap):

- `templates/form-fields.z.ts` → next to the app's Zod schemas. Reusable input
  schemas (ID, address, password, name, `zAmountInput(bounds)`), `inputToCents`,
  and `firstError(errors)` which normalises string *and* Standard-Schema issue errors.
- `templates/app-form.tsx` → `src/components/forms/app-form.tsx`. Exports
  `useAppForm` with field components `TextField`, `PasswordField`, `AmountField`
  and form component `SubmitButton`, plus the shared contexts.
- `templates/admin-form.tsx` → only if the app has an admin/back-office area
  with its own controls. Separate `useAdminForm` (+ `withAdminForm`) sharing the
  same contexts, in its own module so admin-only code (webauthn, lookups) never
  lands in user bundles. Ships `AdminTextField`, `SegmentedField` (single-choice
  pill toggles, `fieldset`/`legend` + `aria-pressed`), `CheckboxField`,
  `StepUpField` (`submitOnVerify` submits the moment a passkey verifies — single-
  action forms only), `UserLookupField`, and form components `AdminSubmitButton`
  + `AdminFormError` (renders the form-level `validators.onSubmit` message).
- `templates/section-fields.example.tsx` → reference for a *very large* form
  (settings/config) split into sections: give that form its own
  `createFormHookContexts` + `createFormHook` with domain field components
  (number-with-unit, toggle row, textarea), and one `withForm` component per
  section. Put the contexts in the components file so the hook file can import
  both without a cycle.
- `templates/use-debounced-value.ts` → `src/hooks/`.

Field components must be:
- **Headless-driven**: read everything from `useFieldContext<T>()`; take only
  presentation props (`label`, `hint`, `placeholder`, `transform`…).
- **Accessible**: `useId()` → `<label htmlFor>`; `aria-invalid`;
  `aria-describedby` → the hint/error element; errors rendered with `role="alert"`;
  toggle buttons have `aria-label` + `aria-pressed`; groups of options use
  `<fieldset>` + `<legend>` (lint rules reject `role="group"`/`role="radio"` on divs).
- **Self-subscribing**: each component reads only its own field, so typing never
  re-renders siblings.

## 2. Writing a form

```tsx
const mutation = useMutation({ mutationFn: (v: Payload) => api.thing.post(v) });

const form = useAppForm({
  defaultValues: { name: "", amount: "", verification: {} as StepUp },
  onSubmit: async ({ value, formApi }) => {
    try { await mutation.mutateAsync(toPayload(value)); }
    catch { return; }                 // shown via mutation.error / toast
    toast.success("Saved");
    formApi.reset();
  },
});

return (
  <form noValidate onSubmit={(e) => { e.preventDefault(); form.handleSubmit(); }}>
    <form.AppField name="name" validators={{ onChange: zRequiredName }}>
      {(f) => <f.TextField label="Name" autoComplete="name" />}
    </form.AppField>
    {mutation.isError && <Notice>{mutation.error.message}</Notice>}
    <form.AppForm>
      <form.SubmitButton pendingLabel="Saving…">Save</form.SubmitButton>
    </form.AppForm>
  </form>
);
```

Rules:
- A real `<form noValidate>` with a `type="submit"` button. Enter submits; no
  `onClick={mutate}` buttons for submission.
- **Validation lives in `validators`**, never in `mutationFn`. Choose the event:
  `onChange` for live format feedback, `onBlur` for noisy fields (addresses),
  `onSubmit` for "required" rules that would nag while typing.
  Submit runs `onChange` + `onBlur` + `onSubmit` validators, so you don't need
  to repeat a schema under `onSubmit`.
- Submit-time errors clear on the next change (form-core behaviour), so an
  `onSubmit` error can't permanently lock `canSubmit`.
- `isSubmitting` replaces every `submitting` / `busy` / `isLoading` flag.
- Server/derived data (lookup results, a previewed plan, "create vs update"
  mode) is **not** form input — keep it in Query cache or a small `useState`.
- Transform-on-input (`uppercase`, digits only, trim) goes in the field's
  `transform` prop / `handleChange(value)`, not in submit.

## 3. Patterns cookbook

**Granular subscriptions (the main perf win).** Never subscribe to all of `s.values`
at page level. Subscribe to the narrowest slice, as low in the tree as possible:
> **Use `useSelector`, never `useStore`.** `import { useStore } from "@tanstack/react-form"`
> is deprecated — it's just a re-export from `@tanstack/react-store`.
> Use `import { useSelector } from "@tanstack/react-form"` — same args
> (`store, selector`); a custom comparator goes in an options object
> `useSelector(store, sel, { compare })`, not as a bare 3rd-arg function.
> Inside a field component: `useSelector(field.store, (s) => s.meta.errors)`.
```tsx
import { useSelector } from "@tanstack/react-form";
// page needs only these to lay out; amount/note keystrokes don't re-render it
const mode = useSelector(form.store, (s) => s.values.mode);
// derived UI that follows an input lives inside Subscribe
<form.Subscribe selector={(s) => ({ cents: inputToCents(s.values.amount), canSubmit: s.canSubmit })}>
  {({ cents, canSubmit }) => <><Summary cents={cents} /><button disabled={!canSubmit}/></>}
</form.Subscribe>
```
Selectors returning objects are fine (shallow-compared).

**Validators that depend on async data** (balance, limits): build the schema at
render (`zAmountInput({ max: balance, maxMessage })`) and pass it; field options
are re-synced each render. Re-run it when another field changes with
`onChangeListenTo: ["walletType"]`.

**Cross-field** (confirm password):
```tsx
validators={{ onChangeListenTo: ["password"],
  onChange: ({ value, fieldApi }) =>
    value !== fieldApi.form.getFieldValue("password") ? "Passwords don't match." : undefined }}
```
Form-level rules ("at least one row", "pick a user") → `useForm({ validators: { onSubmit: ({ value }) => msg } })`,
render with `<form.Subscribe selector={(s) => firstError(s.errors)}>`.

**Debounced async validation + showing the result** (recipient/sponsor lookup):
```tsx
const recipientQuery = (q: string) => queryOptions({ queryKey: ["recipient", q], queryFn: …, retry: false, staleTime: 60_000 });

<form.Field name="recipient" validators={{
  onChange: ({ value }) => firstError(zUserIdInput.safeParse(value).error?.issues ?? []) ?? undefined,
  onChangeAsyncDebounceMs: 400,           // async runs only after sync passes
  onChangeAsync: async ({ value }) => {
    try { await queryClient.fetchQuery(recipientQuery(value)); }
    catch (e) { return e instanceof Error ? e.message : "Not found"; }
  },
}}>
// display: read the same cache entry, never refetch from the UI
const meta = useSelector(form.store, (s) => s.fieldMeta.recipient);
const { data } = useQuery({ ...recipientQuery(query), enabled: false });
const loading = !!meta?.isValidating;
```
If the value comes from props/URL and never fires a change event (e.g. a
locked invite code), use a debounced `useQuery` hook instead
(`useDebouncedValue` + `enabled`).

**Arrays** (row editors, per-item amounts):
```tsx
<form.Field name="rows" mode="array">
  {(rows) => <>
    {rows.state.value.map((_, i) => (
      <form.Field key={i} name={`rows[${i}].level`} validators={{ onChange: ({ value }) => levelError(value) }}>
        {(f) => <input value={f.state.value} onChange={(e) => f.handleChange(e.target.value)} />}
      </form.Field>))}
    <button type="button" onClick={() => rows.pushValue(emptyRow())}>Add</button>
  </>}
</form.Field>
```
Use `removeValue(i)`, `replaceValue(i, v)`, `form.setFieldValue("rows", next)` for bulk edits.

**Nested objects**: name fields by path — `range.startLevel`, `address.city`.
Types follow the path.

**"Any change makes X stale"** (a server preview): form-level listener instead
of calling `resetX()` in every `onChange`:
```tsx
listeners: { onChange: ({ fieldApi }) => { if (PLAN_FIELDS.has(fieldApi.name)) setPlan(null); } }
```
Programmatic writes that must not trigger it: `form.setFieldValue(name, v, { dontRunListeners: true })`.

**Defaults that depend on loaded data** (pick the wallet with a balance):
store the user's *choice* (`""` = none) and derive the effective value at render.
No syncing `useEffect`.

**Reset when reopening** (sheets, dialogs, "Assign #123" panels): remount the
form with a `key` — a fresh id per opening (`setSession(Date.now())`) or the
target's id. Do **not** rely on unmount: animated exits (AnimatePresence) keep
the old instance alive and reopening revives it with stale values.

**Multiple tiny forms on one page** (dev tools, per-row actions): one `useForm`
per independent action, each with its own `isSubmitting`.

**Gating a destructive button until valid** (keeps old UX):
```tsx
<form.Subscribe selector={(s) => zDesc.safeParse(s.values.description).success && zStepUp.safeParse(s.values.verification).success}>
  {(ready) => <SubmitButton disabled={!ready}>Confirm delete</SubmitButton>}
</form.Subscribe>
```

**Payload schema that mirrors the backend** (e.g. `zManageFundSchema`): build the
payload in one `toPayload(values)` helper, validate it in the form-level
`validators.onSubmit` (return the first issue's message), and call the same
helper in `onSubmit`. Render via `AdminFormError` / a `Subscribe` on `s.errors`
— never `toast.error` + `return` inside `onSubmit`.

**One form, several actions** (approve / reject sharing a verifier): pass the
action as submit meta and branch in `onSubmit`:
```tsx
useForm({ defaultValues, onSubmitMeta: { action: "approve" as "approve" | "reject" },
  onSubmit: async ({ value, meta }) => { if (meta.action === "reject" && !value.reason.trim()) …; } });
<button type="button" onClick={() => form.handleSubmit({ action: "reject" })}>Reject</button>
```
Rules that depend on the action live in `onSubmit` (validators can't see meta).

**Splitting a form across files**: `withForm({ ...formOptions, render: ({ form }) => … })`
gives each section a fully typed `form` prop. Share defaults via `formOptions`.

**Fixed-shape tables** (rows never added/removed): map over the *default* rows
and bind each cell to `rows[${i}].col` — don't `handleChange(nextArray)` on the
whole array per keystroke (that re-renders every row).

**Wrapping children in `<form>`**: if the parent spaces children with
`space-y-*` / `gap-*` on direct children, give the `<form>` the same spacing
class — `display: contents` does not make CSS child selectors reach through.

## 4. What stays `useState`

- A single standalone input that drives a query (search box, date picker for a
  report) — or put it in the URL (nuqs / router search params) if shareable.
- Visual-only toggles: show password, active tab, accordion/sheet open.
- On-chain / multi-step process phases (`approving` → `mining` → `done`), tx hashes.
- Table row selection.
- **An existing Zustand store that already does the job well**: state shared
  by several distant components (multi-panel flow, tabs + submit + ledger) and
  read through narrow per-field selector hooks. Don't churn it into a form —
  just make sure inputs bound to it are labelled and validated.
- Dead code (components nothing imports) — note it, don't migrate it.

## 5. Auditing / migrating an existing app

1. Inventory:
   ```bash
   grep -rlE "<input|<textarea|<select|<Input" src | xargs grep -LE "useAppForm|useForm"
   grep -rc "useState" src | sort -t: -k2 -nr | head -30
   ```
   Classify each hit: real form → migrate; single control / visual state → leave (§4).
   Forms already on `useForm` but with inline inputs → move to the shared field
   components and Zod validators.
2. Per form: list fields → `defaultValues`; list every `if/throw` in submit →
   validators; list loading/error flags → `isSubmitting` / mutation state;
   list effects → derived values, listeners or keyed remounts.
3. Keep behaviour: same messages, same disabled rules, same reset-after-success,
   same API payload (trim/convert in `onSubmit`).
4. Verify: typecheck, lint, build; then in the browser — type into a field and
   confirm label→input focus, error text + `aria-invalid`, debounced lookups fire
   once (network panel), submit blocked when invalid, reset after success,
   reopen-resets for sheets. Check the user bundle didn't gain admin code.

## 6. Pitfalls seen in practice

- `form.Field` is untyped glue; prefer `form.AppField` + field components so
  props are checked and markup is shared.
- Don't read `form.state.values` during render to drive UI — it won't
  re-render. Use `useSelector`/`form.Subscribe`
  (`useSelector` for logic in the component, `Subscribe` to re-render only a subtree). (Reading it inside handlers is fine.)
- `validators.onChange` receiving a *function* must return `string | undefined`;
  receiving a *Zod schema* returns issue objects — always display through `firstError`.
- `onSubmit` closures may reference values declared later in the component
  (resolved user id, selected wallet); they run at submit time, after render.
- `canSubmit` is `true` before first interaction; gate submit buttons on your
  own "ready" selector when the old UI kept them disabled until valid.
- Generic field components (`SegmentedField<T>`) lose `T` through
  `createFormHook`; type option arrays `as const` or with an explicit
  `SegmentOption<"a" | "b">[]` so values still check.
- `useQuery` with `enabled` on every keystroke (e.g. `length >= 6`) fires a
  request per character — debounce the key or use an async validator.
- Shell-based bulk edits (perl/sed) of JSX: `${i}` / `$1[` get interpolated or
  mangled; prefer the Edit tool, and always re-run the typechecker after.
