---
name: instant-route-feedback
description: Make every route tap respond instantly in a React + TanStack Router (+ TanStack Query) app — skeleton pending component for code-split routes, Suspense fallback in the persistent layout, a global top progress bar, idle-time + hover/touch-start route preloading from the menu config, table skeletons instead of spinners, keepPreviousData on paginated listings, sane QueryClient defaults, and tap-delay CSS. Use when asked to add skeletons / suspense / "immediate tap response" / "page feels frozen on click" / "show loading state while navigating".
---

# Instant route feedback (skeletons + preload)

Goal: the moment the user taps a menu item, the screen changes — a page
skeleton (while the route's code chunk loads) or a table skeleton (while its
data loads) — instead of the old page sitting there frozen, or a big centred
spinner replacing the whole card on every page change.

Reference implementations (read them if the target looks similar):
- a TanStack Router web app (`apps/web`): the suspense / pending-component change
- a second app (`skeleton.tsx`, `use-route-preload.ts`)

## 0. Survey the target first

Before writing anything, find:
1. Where the router is created (`router.tsx` or `main.tsx`: `createRouter(...)`)
   and whether `autoCodeSplitting` / lazy routes are on (vite.config).
2. Where the `QueryClient` is created.
3. The persistent shell: the layout that renders sidebar/navbar around
   `<Outlet />` / `children` and stays mounted across navigation. If a page
   route renders its own `<BaseLayout>` (e.g. `routes/dashboard.tsx` wrapping
   itself) move it under the shared layout route so the shell does not
   remount on every tap (e.g. moving `/dashboard` → `/_user/dashboard`).
4. The menu config type (`MenuItem { path, search?, children? }`) and the
   components that render it (sidebar, bottom nav, "more" drawer).
5. The theme tokens (brand colour classes, `bg-muted`, etc.), `cn` helper path,
   whether `tw-animate-css` is loaded (for `animate-in fade-in`).
6. The listing pages: `grep -rln "<DataTable" src` and how they show loading
   (usually `isLoading ? (<div>…<Loader2 …/>…</div>) : isError ? …`).
7. Lint rules (biome: `useSemanticElements` rejects `role="status"` on a div —
   use `<output className="block">`).

## 1. `components/ui/skeleton.tsx`

Four exports. Adapt colours/radii/paddings to the project's page container so
the skeleton lines up with real pages (same `container mx-auto max-w-* p-*`).

```tsx
import { useIsFetching, useIsMutating } from "@tanstack/react-query";
import { useRouterState } from "@tanstack/react-router";
import { cn } from "@/lib/utils";

/** a shimmering placeholder block - size it with className */
export function Skeleton({ className }: { className?: string }) {
  return (
    <div aria-hidden className={cn("animate-pulse rounded-xl bg-slate-200/70", className)} />
  );
}

/** placeholder rows for a table or list while its data loads */
export function TableSkeleton({ rows = 6 }: { rows?: number }) {
  return (
    <output className="block space-y-2.5" aria-label="Loading">
      <Skeleton className="h-10 w-full rounded-2xl" />
      {Array.from({ length: rows }, (_, i) => (
        <div key={i} className="flex items-center gap-3 px-1">
          <Skeleton className="size-8 shrink-0 rounded-lg" />
          <Skeleton className="h-4 flex-1" />
          <Skeleton className="hidden h-4 w-1/5 sm:block" />
          <Skeleton className="h-4 w-16" />
        </div>
      ))}
    </output>
  );
}

/** generic page placeholder: header, 4 stat tiles, a table card */
export function PageSkeleton() {
  return (
    <output className="block p-4 sm:p-6 lg:p-8 space-y-6 animate-in fade-in duration-200" aria-label="Loading page">
      <div className="flex items-center gap-3">
        <Skeleton className="size-12 rounded-2xl" />
        <div className="space-y-2">
          <Skeleton className="h-6 w-44" />
          <Skeleton className="h-3.5 w-64 max-w-[60vw]" />
        </div>
      </div>
      <div className="grid grid-cols-2 lg:grid-cols-4 gap-3 sm:gap-4">
        {Array.from({ length: 4 }, (_, i) => (
          <div key={i} className="rounded-2xl border border-border p-4 space-y-3">
            <Skeleton className="h-3 w-20" />
            <Skeleton className="h-7 w-28" />
          </div>
        ))}
      </div>
      <div className="rounded-2xl border border-border p-4 sm:p-6">
        <TableSkeleton />
      </div>
    </output>
  );
}

/** thin bar at the top while a route is pending or any query/mutation runs */
export function GlobalProgressBar() {
  const routing = useRouterState({ select: (s) => s.status === "pending" });
  const fetching = useIsFetching() > 0;
  const mutating = useIsMutating() > 0;
  const active = routing || fetching || mutating;
  return (
    <div
      aria-hidden
      className={cn(
        "pointer-events-none fixed inset-x-0 top-0 z-[100] h-0.5 overflow-hidden transition-opacity duration-300",
        active ? "opacity-100" : "opacity-0 delay-150",
      )}
    >
      <div className="h-full w-1/3 bg-gradient-to-r from-transparent via-primary to-transparent animate-[progress-slide_1s_ease-in-out_infinite]" />
    </div>
  );
}
```

Tailwind v4 uses `bg-linear-to-r`; v3 uses `bg-gradient-to-r` — match the project.
If biome complains about `noArrayIndexKey`, add the ignore comment only if the
rule actually fires (an unused suppression is itself a warning).

## 2. `hooks/use-route-preload.ts`

Warms every menu route's chunk one-per-idle-slot after the shell mounts, and
returns a `preload(item)` to fire on pointer-enter / pointer-down / focus.
Key the effect on a joined path string — menu arrays are often rebuilt on
every render (filtered by role/feature flags), which would restart the queue.

```ts
import { type AnyRoute, useRouter } from "@tanstack/react-router";
import { useEffect } from "react";
import type { MenuItem } from "@/config/menu";

// Safari (and in-app webviews) lack requestIdleCallback
const idle = (cb: () => void) =>
  typeof window.requestIdleCallback === "function"
    ? window.requestIdleCallback(cb, { timeout: 2000 })
    : setTimeout(cb, 300);

const flatten = (items: MenuItem[]): MenuItem[] =>
  items.flatMap((item) => [item, ...flatten(item.children ?? [])]);

export function useRoutePreload(menuItems: MenuItem[]) {
  const router = useRouter();
  // menu arrays are rebuilt on every render; key the warm-up on the paths
  const paths = flatten(menuItems)
    .flatMap((item) => (item.path ? [item.path] : []))
    .join("|");

  useEffect(() => {
    const byPath = router.routesByPath as unknown as Record<string, AnyRoute | undefined>;
    const queue = paths
      .split("|")
      .map((path) => path && (byPath[path] ?? byPath[`${path}/`]))
      .filter((route): route is AnyRoute => !!route);

    let cancelled = false;
    const next = () => {
      const route = queue.shift();
      if (cancelled || !route) return;
      Promise.resolve(router.loadRouteChunk(route))
        .catch(() => {})
        .finally(() => idle(next));
    };
    idle(next);
    return () => {
      cancelled = true;
    };
  }, [router, paths]);

  return (item: MenuItem) => {
    if (!item.path) return;
    router.preloadRoute({ to: item.path, search: item.search ?? {} }).catch(() => {});
  };
}
```

Adapt the `MenuItem` import/fields (`path`, `search`, `children`) to the
project's menu type.

## 3. Router options

```ts
createRouter({
  // ...existing
  defaultPreload: "intent",
  defaultPreloadDelay: 0,
  defaultPreloadStaleTime: 0, // let React Query own data freshness
  // a route still fetching its code chunk swaps to a skeleton almost at once
  // instead of leaving the old page on screen (the default waits 1s)
  defaultPendingComponent: PageSkeleton,
  defaultPendingMs: 80,
  defaultPendingMinMs: 200,
});
```

## 4. QueryClient defaults

```ts
new QueryClient({
  defaultOptions: {
    queries: {
      // revisiting a page within this window renders from cache with no
      // refetch; past it, cached data still shows instantly while it refreshes
      staleTime: 15_000,
      gcTime: 10 * 60_000,
      retry: 1,
    },
  },
});
```

Do NOT set `placeholderData: keepPreviousData` globally — a component that
switches entity id (user lookup, team root) would flash the previous entity.

## 5. Persistent layout

In the shell (BaseLayout / PersistentLayout):
- render `<GlobalProgressBar />` as the first child of the outer div;
- wrap the page slot: `<main …><Suspense fallback={<PageSkeleton />}>{children}</Suspense></main>`;
- `const preload = useRoutePreload(menuItems);` and pass it to every menu
  renderer. On each menu `<button>`/`<Link>`:
  ```tsx
  onPointerEnter={() => onPreload?.(item)}
  onPointerDown={() => onPreload?.(item)}
  onFocus={() => onPreload?.(item)}
  ```
  (sidebar items recursively, bottom nav, "more" drawer + its children).
- plain `<a href>` inside the shell (logo etc.) → `<Link to>` so it doesn't
  full-reload.

## 6. Listing pages

For every page with a server-paginated `useQuery` (key contains `page`/`size`):
- add `placeholderData: keepPreviousData` (import from `@tanstack/react-query`)
  so paging/filtering keeps the old rows on screen while the next page loads
  (`isLoading` stays false, so the table never gets swapped for a spinner);
- if the key also contains an entity discriminator (root id, left/right
  position, user id) keep previous only when that part matches:
  ```ts
  placeholderData: (prev, prevQuery) =>
    prevQuery?.queryKey[1] === rootId ? prev : undefined,
  ```
- replace the `isLoading ? (<div …><Loader2 …/>…Loading…</div>) : …` block
  with `<TableSkeleton />`; drop `Loader2` from the lucide import when unused.
- in the shared `DataTable`, swap the pending row's spinner for
  `<TableCell className="text-left" colSpan={…}><TableSkeleton rows={4} /></TableCell>`.

With 20+ pages, a small Python codemod is fine (regex on
`useQuery\(\{\n(\s+)queryKey: \[[^\]]*\bpage\b` and on the lazy
`isLoading \? \(\n\s*<div.*?</div>\n\s*\) : ` block when it contains
`Loader2`), then run the formatter and **review the key list** for the
entity-discriminator case above. Run the formatter only on the touched files,
or revert unrelated files it reformats.

## 7. CSS (global stylesheet)

```css
/* Global loading bar (components/ui/skeleton.tsx GlobalProgressBar) */
@keyframes progress-slide {
  0% { transform: translateX(-100%); }
  100% { transform: translateX(300%); }
}

/* Snappier taps on mobile and in-app webviews: drop the legacy ~300ms
   double-tap-zoom wait on interactive elements and the grey tap flash. */
a, button, [role="button"], input, select, textarea, label {
  touch-action: manipulation;
  -webkit-tap-highlight-color: transparent;
}
```

## 8. Stale-chunk safety net

If not already present in the entry file:
```ts
// Reload the page when a lazy-loaded chunk fails to fetch (stale tab after deploy).
window.addEventListener("vite:preloadError", () => window.location.reload());
```

## 9. Verify

1. Typecheck + lint.
2. Start the dev server, sign in, open the network panel: after the shell is
   idle, `?tsr-split=component` requests for the menu routes should appear on
   their own.
3. Patch `window.fetch` in the page (debug only) to delay list endpoints ~2s,
   tap a listing menu item, screenshot immediately: header + `TableSkeleton`
   should be visible, then the real table. Page forward: old rows stay, the
   top progress bar runs.
4. Report anything not converted (non-listing pages with bespoke spinners are
   left alone unless asked).
