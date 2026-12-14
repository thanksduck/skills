---
name: listing-page
description: Scaffold a full-stack paginated/sortable/filterable listing page in a Bun monorepo (Elysia + Drizzle API, TanStack Router web app) — Elysia+Drizzle backend triad (validation/controller/service) plus the TanStack Router route, Zod search schema, columns file, page component, and the shared DataTable (react-table + nuqs). Use when asked to add a listing/table page for a new entity, a "list <entities>" endpoint, or when referencing the transaction/withdrawal listing pattern.
---

# Listing page (Elysia + Drizzle + TanStack + nuqs)

This is the pattern used by every table-listing page in the original project (transactions,
withdrawals, deposits, level-income-power, plans, team direct/entire, …).
Six files, two of them wiring/registration only. `apps/api/src/controllers/user-controllers/transactions-controller.ts`
and its sibling files (listed under "Reference example" below) are the
canonical worked example — read them alongside this doc rather than trusting
this doc's snippets verbatim, since conventions drift as the codebase grows.

There used to be a backend-only version of this at
`docs/LLM_LISTING_API_GUIDE.md`. That doc had gone stale (wrong import names,
missing the whole frontend half) and has been refreshed to point here — this
skill is now the source of truth for the full pattern.

## 0. Before writing anything

- Confirm the Drizzle table exists (`apps/api/src/db/schema`). This skill
  only covers the *listing* (read) side, not table creation.
- Decide scope: user-only (self-scoped, `protectedUser`), admin (sees
  everyone, `protectedAdmin`), or both. Transactions has both — that's the
  richest reference if you need it.
- Grep `apps/api/src/lib/validations/_common/` (`_listing.ts`, `_wallet.ts`,
  `_user.ts`, `_deposit.ts`, `_auth.ts`) for field helpers you need
  (`idField`, `uuidField`, `amountField`, `dateStringField`,
  `walletTypeEnumField`, etc.) before inventing new inline `t.*` schemas.
- Pick the closest existing entity as your template — `transactions` is the
  most complete (has relations via `with`, an admin variant, and a frontend
  page). Copy its shape, don't copy `docs/LLM_LISTING_API_GUIDE.md`'s
  generic `<Entity>` snippets — they're illustrative, not literal.

## Backend — 3 files + 2 registrations

### 1. Validation
`apps/api/src/lib/validations/listing-validations/<entity>-listing-validation.ts`

```ts
import { t } from "elysia";
import {
  baseListing,
  idField,
  orderDirectionField,
  otherCommonListing,
  searchField,
  uuidField, // pull whatever field helpers your entity needs
} from "../_common";

const minimal<Entity> = t.Object({
  id: uuidField,
  // ...whichever columns the list response returns / can be filtered on
  createdAt: dateStringField,
});
export type Minimal<Entity> = typeof minimal<Entity>.static;

export const List<Entity>Schema = t.Partial(
  t.Composite([
    baseListing,
    otherCommonListing,
    minimal<Entity>,
    t.Object({
      order: orderDirectionField,
      // Real code uses an explicit literal union here, not t.KeyOf(...) —
      // matches what the frontend Zod schema needs to mirror.
      orderBy: t.Optional(t.Union([t.Literal("id"), t.Literal("createdAt")])),
      search: searchField,
      userId: idField, // only if this listing is ever user-scoped
    }),
  ]),
);
export type List<Entity>s = typeof List<Entity>Schema.static;
```

There is no `_select_<entity>` base-selection schema in this codebase (the
old doc implied one via `t.Pick`) — just hand-write `minimal<Entity>` as an
inline `t.Object` using the shared field helpers.

Register the export in `listing-validations/index.ts`.

### 2. Controller
`apps/api/src/controllers/<scope>-controllers/<entity>-controller.ts`

```ts
import Elysia from "elysia";
import { MESSAGES } from "$/lib/constants"; // plural — not "MESSAGE"
import { <entity>ListingService } from "$/lib/services";
import { List<Entity>Schema } from "$/lib/validations";
import { protectedUser } from "$/pre-processor"; // or protectedAdmin

export const <entity>Controller = new Elysia({
  name: "<entity>_controller",
  prefix: "/<entity>s",
  detail: { tags: ["<Entity>s"] },
})
  .use(protectedUser)
  .get(
    "/list",
    async ({ query, user, status }) => {
      try {
        query.userId = user.id; // self-scope; omit entirely in an admin controller
        const data = await <entity>ListingService.list<Entity>FromQuery(query);
        return { success: true, message: MESSAGES.COMMON.TASK_SUCCESS, data };
      } catch (error) {
        console.error("<Entity> list error:", error);
        return status(400, {
          success: false,
          message: error instanceof Error ? error.message : MESSAGES.COMMON.SERVER_BUSY,
        });
      }
    },
    {
      query: List<Entity>Schema,
      detail: { summary: "Get <entity> list", description: "..." },
    },
  );
```

Use `MESSAGES` (plural, from `$/lib/constants`) and plain `console.error` —
that's what transactions/withdrawal controllers actually do. (`erLog` from
`$/lib/utils` exists and is used elsewhere in the codebase, but not by the
listing controllers; don't assume it's required.)

If you need both a user-scoped and an admin-scoped listing, add a second
controller file (`<entity>-admin-controller.ts`) reusing the same service
and schema, swap `protectedUser`→`protectedAdmin`, and drop the
`query.userId = user.id` line so it sees every user's rows.

Register with `.use(<entity>Controller)` in the scope's `index.ts`
(`apps/api/src/controllers/user-controllers/index.ts` or
`admin-controllers/index.ts`).

### 3. Service
`apps/api/src/lib/services/<domain>-services/<entity>-listing-service.ts`

```ts
import { type Operators, operators, sql } from "drizzle-orm";
import { db } from "$/db";
import { <entity>sTable } from "$/db/schema";
import type { List<Entity>s, Minimal<Entity> } from "$/lib/validations";
import { type OtherCommonListing, PAGINATION } from "$/lib/validations/_common";
import type { ListingQueryWithFilters } from "$/types";

// The frontend imports this type directly for its column defs — don't
// hand-duplicate a matching type on the frontend.
export type <Entity>Row = Awaited<
  ReturnType<<Entity>ListingService["list<Entity>"]>
>["list"][number];

class <Entity>ListingService {
  async list<Entity>FromQuery(query: List<Entity>s) {
    const { page = PAGINATION.DEFAULT_PAGE, size = PAGINATION.DEFAULT_PAGE_SIZE,
      order, orderBy, search, fromDate, toDate, userId, ...filter } = query;
    return this.list<Entity>({
      sorting: { order, orderBy, search },
      pagination: { page, size },
      other: { fromDate, toDate, userId },
      filter,
    });
  }

  async list<Entity>(
    args: ListingQueryWithFilters<Minimal<Entity>, OtherCommonListing & { userId?: number }>,
  ) {
    const { page, size: limit } = args.pagination;
    const offset = limit * (page - 1);
    const { search, order = "desc", orderBy = "createdAt" } = args.sorting;
    const { /* destructure your filter fields */ } = args.filter;
    const { fromDate, toDate, userId } = args.other;

    const RAW = (t: typeof <entity>sTable, { eq, and, ilike, or, gte, lte }: Operators) => {
      const conditions = [];
      if (search) conditions.push(ilike(sql`${t.id}::text`, `%${search}%`));
      // if (someField) conditions.push(eq(t.someField, someField));
      if (userId) conditions.push(eq(t.userId, userId)); // adjust to relation shape
      if (fromDate) conditions.push(gte(t.createdAt, new Date(fromDate)));
      if (toDate) conditions.push(lte(t.createdAt, new Date(toDate)));
      return and(...conditions) ?? sql`1=1`;
    };

    return db.transaction(async (tx) => {
      const list = await tx.query.<entity>sTable.findMany({
        where: { RAW },
        limit,
        offset,
        orderBy: { [orderBy]: order },
        // with: { relatedThing: { columns: {...} } }, // add relations as needed
      });
      const total = await tx.$count(<entity>sTable, RAW(<entity>sTable, operators));
      return {
        list,
        pagination: { page, size: limit, total, hasPrevious: page > 1, hasNext: offset + list.length < total },
      };
    });
  }
}
export const <entity>ListingService = new <Entity>ListingService();
```

Register the export in the domain's `services/index.ts`, and confirm that
domain index is itself re-exported from `apps/api/src/lib/services/index.ts`.

## Frontend — Zod schema, route, columns, page (reuses the shared DataTable)

### 1. Zod search schema
`apps/web/src/_definitions/<domain>.z.ts`

```ts
import z from "zod";
import { zBaseListing, zCommonListing, zOrderDirectionField, zSearchField } from "./listing.z";

export const z<Entity>ListSchema = zBaseListing.extend(zCommonListing.shape).extend({
  order: zOrderDirectionField,
  orderBy: z.enum(["id", "createdAt"]).optional(), // mirror the backend's orderBy literal union
  search: zSearchField,
  // ...mirror whatever filter fields the backend's minimal<Entity> exposes
});
export type Z<Entity>List = z.infer<typeof z<Entity>ListSchema>;
```

Build from the shared primitives in `apps/web/src/_definitions/listing.z.ts`
(`zBaseListing`, `zCommonListing`, `zSearchField`, `zOrderDirectionField`) —
don't hand-roll page/size/date fields.

### 2. Route
`apps/web/src/routes/<segment>/<entity>.tsx`

```tsx
import { createFileRoute } from "@tanstack/react-router";
import { z<Entity>ListSchema } from "@/_definitions";
import <Entity>Page from "@/components/pages/<entity>-page";

export const Route = createFileRoute("/<segment>/<entity>")({
  component: RouteComponent,
  validateSearch: (search) => z<Entity>ListSchema.parse(search),
});

function RouteComponent() {
  return <<Entity>Page />;
}
```

`routeTree.gen.ts` regenerates itself once this file exists (TanStack Router
vite plugin) — never hand-edit it.

### 3. Columns
`apps/web/src/components/pages/<entity>-columns.tsx`

```tsx
import type { <Entity>Row } from "@api/lib/services";
import type { ColumnDef } from "@tanstack/react-table";

export const <entity>Columns: ColumnDef<<Entity>Row>[] = [
  { accessorKey: "id", header: "ID", size: 180 },
  { accessorKey: "createdAt", header: "Date", cell: ({ row }) => formatDate(row.getValue("createdAt")) },
  // ...
];
```

Import `<Entity>Row` from `@api/lib/services` (the type the service file
exports) rather than duplicating it — that's what keeps the columns file in
sync with the API response shape. Colocate any cell-renderer components
(id-copy button, status/type badges, date/time split cell, amount cell) in
this same file; `transaction-columns.tsx` has working examples of each of
these idioms to copy from — there's no shared column-helper library yet.

### 4. Page
`apps/web/src/components/pages/<entity>-page.tsx`

```tsx
import { api } from "@lib";
import { useQuery } from "@tanstack/react-query";
import { DataTable } from "@/components/tables/data-table";
import { Route } from "@/routes/<segment>/<entity>";
import { <entity>Columns } from "./<entity>-columns";

export default function <Entity>Page() {
  const query = Route.useSearch();
  const { page = 1, size = 15, ...restQuery } = query;

  const { data, isLoading, isError } = useQuery({
    queryKey: ["fetch_<entity>_list", page, size, restQuery],
    queryFn: async () => {
      const { data } = await api.users.<entity>s.list.get({ query: { page, size, ...restQuery } });
      if (!data?.data) throw new Error("Failed to fetch <entity>s.");
      return data.data;
    },
  });

  return (
    // ...loading/error states, then:
    <DataTable
      columns={<entity>Columns}
      data={data}
      serverSide
      sortableColumns={["createdAt"]}
      filters={[{ key: "status", label: "Status", values: [{ value: "active", label: "Active" }] }]}
    />
  );
}
```

- No dedicated `use-<entity>.ts` hook exists anywhere in this repo for
  listings — inline `useQuery` in the page component is the norm. Don't
  invent a hook wrapper unless the fetch is genuinely reused in more than
  one place.
- `api` is the Eden Treaty client (`@lib` → `packages/libs/src/api/index.ts`),
  fully typed end-to-end against the Elysia `App` type — call shape is
  `api.<scope>.<entity>s.list.get({ query })`.
- `DataTable` (`apps/web/src/components/tables/data-table.tsx`) is the one
  shared, generic table component — 14+ listing pages already use it. It
  owns pagination, sorting, search, per-column filters, and column
  visibility. **Never reimplement this UI** — just pass `columns`, `data`,
  `serverSide`, `sortableColumns`, and `filters`.
- **Split responsibility, not redundancy:** the route's `validateSearch` +
  `Route.useSearch()` (Zod) gives you typed initial search params for the
  query key on mount; `DataTable` internally owns the actual
  read-modify-write cycle of those same URL params via `nuqs`'s
  `useQueryStates` (page/size/search/orderBy/order/filter keys), driving
  every click (page, sort, filter, search). Both operate on the same URL
  keys at once — that's intentional.

### 5. Nav (optional)
If the page needs a menu entry, add it to `apps/web/src/config/menu.ts`.

## Quick checklist

- [ ] `listing-validations/<entity>-listing-validation.ts` + export in its `index.ts`
- [ ] `<scope>-controllers/<entity>-controller.ts` (+ admin variant if needed) + `.use()` in scope `index.ts`
- [ ] `<domain>-services/<entity>-listing-service.ts` (exports `<Entity>Row`) + export in its `index.ts`
- [ ] `_definitions/<domain>.z.ts` → `z<Entity>ListSchema`
- [ ] `routes/<segment>/<entity>.tsx` with `validateSearch`
- [ ] `components/pages/<entity>-columns.tsx`
- [ ] `components/pages/<entity>-page.tsx` rendering `<DataTable>`
- [ ] menu entry in `config/menu.ts` (optional)

## Reference example

`transactions` is the fullest worked example (has both user + admin
controller variants and relation-fetching in the service):

- `apps/api/src/lib/validations/listing-validations/transaction-listing-validation.ts`
- `apps/api/src/controllers/user-controllers/transactions-controller.ts`
- `apps/api/src/controllers/admin-controllers/transactions-admin-controller.ts`
- `apps/api/src/lib/services/wallet-services/transaction-listing-service.ts`
- `apps/web/src/_definitions/wallet.z.ts` (`zTransactionListSchema`)
- `apps/web/src/routes/_user/transactions.tsx`
- `apps/web/src/components/pages/transaction-columns.tsx`
- `apps/web/src/components/pages/transaction-page.tsx`
