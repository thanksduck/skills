---
name: team-graph-viz
description: Build a lazy-loading, pan/zoom tree visualization for a referral/team/org downline (a "team graph" or "org chart" feature) adapted to the current project's data shape and design system. Use when the user asks to add a team graph, referral tree, downline visualization, org chart, or hierarchy graph page, or references porting this feature from another project.
---

# Team graph visualization

A pattern for adding a visual, expandable tree of a user's downline/team/org
hierarchy — pan and zoom, lazy-loaded per node, no charting library required.
Originally built for a referral-MLM "team graph" page; the shape generalizes
to any adjacency-list hierarchy (org chart, category tree, comment thread).

Do not copy files verbatim between projects. Each project has its own data
shape, API client, component library, and theme tokens — re-derive the
implementation against those, using this doc as the algorithm + checklist,
not as a diff to paste.

## 0. Before writing anything

Research the target project first, in parallel if possible:
- Backend: how is the hierarchy stored? Look for a self-referencing
  adjacency table (`parentId`/`referredBy`/`managerId` pointing at the same
  table). Find any existing paginated "children of X" endpoint — you can
  usually reuse it as-is for lazy loading instead of inventing a new
  nodes+edges payload.
- Frontend: router style (file-based vs config-based), API client style
  (tRPC/Eden/REST+fetch/GraphQL), existing state library (zustand/redux/
  jotai/context), and component library + theme tokens (never hardcode
  colors — grep for how existing "card" or "badge" components pull
  `bg-card`/`border-border`/`text-primary`-style tokens and match that).
- Check whether a graph/diagram library is already installed
  (`react-flow`/`@xyflow/react`, `d3`, `visx`, `cytoscape`). If yes, prefer
  it. If no, the custom SVG+div approach below is intentionally
  dependency-free and was chosen over adding one — raise it as a choice with
  the user rather than silently adding a new package.

## 1. Data model: don't fetch a graph payload

The backend does **not** need a dedicated "graph" endpoint that returns a
big nodes[]/edges[] tree. That over-fetches and doesn't scale past a few
hundred nodes. Instead:

- Reuse (or add) a paginated "list children of node X" endpoint — the same
  one a plain team/org table view would use.
- Add one small "single node" endpoint (`GET /team/node?userId=`) that
  returns just one member's card data, for seeding the root (and any node
  reopened after a cache miss).
- The frontend builds the tree incrementally in client state as the user
  expands nodes and clicks "load more" on paginated children. Edges are
  derived client-side from `parentId`/`childrenIds` — never fetched
  separately.

This keeps every request small and bounded, and lets the same backend
endpoints serve both the plain table view and the graph view.

## 2. Frontend state: normalized node cache

A small store (zustand or equivalent) keyed by node id:

```ts
interface GraphNode<Member> {
  member: Member;
  parentId: number | null;
  childrenIds: number[];
  childrenPage: number;   // pages of children fetched so far; 0 = never fetched
  childrenTotal: number;  // total child count, from the list endpoint's pagination
  expanded: boolean;      // children have been fetched at least once
  collapsed: boolean;     // children fetched but hidden by the user - distinct from expanded
  loading: boolean;
  error: string | null;
}
```

Actions needed: `reset(rootId)`, `upsertMember(member, parentId)` (seed a
node), `appendChildren(parentId, members, page, total)` (merge a page of
children in, mark expanded, clear collapsed), `select(id)` for a
detail-panel/dialog, `toggleCollapsed(id)` (flip `collapsed` on an
already-expanded node so its subtree can be hidden/reshown without
re-fetching).

A thin data hook wraps the API client:
- `loadNode(id, parentId)` → single-node endpoint → `upsertMember`.
- `loadMoreChildren(parentId, nextPage)` → paginated children endpoint →
  `appendChildren`. Call this with page 1 right after seeding the root so
  the graph isn't just a single floating card.

**Every node needs its own expand affordance, not just the root.** It's easy
to wire auto-expand for the root (`loadNode(root).then(() => loadMoreChildren(root, 1))`)
and stop there, leaving every other node with children but no way to reveal
them — clicking the card only opens the detail dialog/panel, which looks
like a bug ("the graph doesn't expand") rather than a missing feature. Put a
dedicated expand control (chevron/plus icon) on the card itself, separate
from the card's main click target:
- Icon click, `stopPropagation()` so it doesn't also fire the card's
  `onSelect`.
- If `!node.expanded`: call `loadMoreChildren(node.id, 1)` (first fetch).
- If `node.expanded`: call `toggleCollapsed(node.id)` (show/hide the
  already-cached subtree instantly, no refetch).
- Only render the control when the member actually has children (e.g.
  `referralCount > 0`) — leaf nodes get no affordance.
- Icon state: `Plus` when never expanded, `ChevronDown` when
  expanded+visible, `ChevronRight` when expanded+collapsed, spinner while
  `node.loading`.

## 3. Layout algorithm (reuse verbatim — this part is data-shape agnostic)

Classic bottom-up "subtree width" tree layout, recursive, no library:

```ts
const CARD_W = 240, CARD_H = 132, H_GAP = 28, V_GAP = 64, LOAD_MORE_W = 140;

function isOpen(node): boolean {
  return !!node && node.expanded && !node.collapsed;
}

function measureWidth(id, nodes): number {
  const node = nodes[id];
  if (!isOpen(node) || node.childrenIds.length === 0) return CARD_W;
  let width = 0;
  for (const childId of node.childrenIds) width += measureWidth(childId, nodes) + H_GAP;
  if (node.childrenIds.length < node.childrenTotal) width += LOAD_MORE_W + H_GAP;
  return Math.max(width - H_GAP, CARD_W);
}

function layout(id, nodes, left, depth, parentId, out) {
  const node = nodes[id];
  if (!node) return;
  const subtreeWidth = measureWidth(id, nodes);
  const x = left + subtreeWidth / 2 - CARD_W / 2;
  const y = depth * (CARD_H + V_GAP);
  out.positions.push({ id, x, y, width: subtreeWidth, parentId });
  if (!isOpen(node) || node.childrenIds.length === 0) return;
  let cursor = left;
  for (const childId of node.childrenIds) {
    const childWidth = measureWidth(childId, nodes);
    layout(childId, nodes, cursor, depth + 1, id, out);
    out.edges.push({ fromId: id, toId: childId });
    cursor += childWidth + H_GAP;
  }
  if (node.childrenIds.length < node.childrenTotal) {
    out.loadMores.push({ parentId: id, x: cursor + LOAD_MORE_W / 2 - CARD_W / 2, y: (depth + 1) * (CARD_H + V_GAP) });
  }
}
```

A node isn't "expanded" until its first page of children has loaded; while
`childrenIds.length < childrenTotal`, lay out a dashed "Load N more" ghost
card as an extra sibling — pagination lives inside the layout, not as a
separate UI affordance. `isOpen` (expanded-and-not-collapsed) is the single
gate used everywhere a node's subtree would otherwise render — both
`measureWidth` and `layout` must check it, or a collapsed node's stale
width/children will still reserve space or draw edges.

## 4. Rendering: absolutely-positioned divs + one inline SVG, no canvas lib

- Cards are `position: absolute; left/top` divs inside one wrapper div whose
  `style.transform = translate(x,y) scale(s)` gives pan/zoom for free —
  don't reach for `react-flow`/`d3` just for this.
- Edges are one `<svg>` with cubic Bezier `<path>` elements connecting
  parent bottom-center to child top-center:
  `M x1 y1 C x1 midY, x2 midY, x2 y2`. Dashed variant for load-more edges.
  Stroke color should reference the project's border/muted token
  (`var(--border)` or the Tailwind equivalent), not a hardcoded hex, so it
  follows the theme.
- Pan: `pointerdown/move/up` on the container updating `{x, y, scale}`
  state, with `setPointerCapture`/`releasePointerCapture` on the pointer id.
- Zoom: React's synthetic wheel handler can't `preventDefault()` because
  it's passive — attach a real `wheel` listener via `useEffect` with
  `{ passive: false }`, clamp scale roughly 0.25–1.6.
- On first successful layout, auto-center: compute the tree's total width,
  offset so it's horizontally centered in the container, y offset ~48px
  from the top. A "recenter" button re-runs the same calculation on demand.

## 5. Design adaptation checklist

- Card and detail-view markup must reuse the project's *existing* card/
  badge/status-pill/loading-state conventions (read 1-2 already-polished
  pages in the team/user area and match their exact class patterns) — do
  not invent a new visual language for this one page.
- Field set on the card (name, id, wallet/contact, referral+team counts,
  status badge, business/volume total) should map to whatever fields the
  project's existing member/user type actually has — don't assume a `rank`
  field or specific stat names exist; adapt to what the backend returns.
- Detail view on click: reuse whatever the project already has for
  "modal/side panel" (Dialog, Sheet, Drawer) rather than introducing a new
  overlay primitive if one exists.
- Root node gets a visually distinct border/badge ("You"); selected node
  gets a ring/border highlight; both should use the project's `primary`
  token, not a new color.

## 6. Wiring it up

- New route following the project's existing routing convention, ideally
  sibling to the existing team/org table pages (e.g. `/team/graph` next to
  `/team/direct`, `/team/entire`).
- Register in whatever nav/menu config the project uses, next to the
  existing team/org menu entries.
- If the project has a file-based router with a generated route tree
  (TanStack Router, etc.), never hand-edit the generated file — let the
  dev/build command regenerate it after adding the route file.

## Recalling this skill in another project

This file lives in `~/.claude/skills/team-graph-viz/SKILL.md`, which makes
it a **personal skill available in every project automatically** — it isn't
copied per-repo. In a new project, either:
- Just ask directly: "add a team graph / org chart feature like the one we
  built before" — Claude Code will match this skill's description and load
  it, or
- Explicitly invoke it: type `/team-graph-viz` (or reference it by name),
  which loads this file's instructions directly.

Either way, step 0 (research the target project's data model, router,
API client, component library, and existing graph deps) always runs first —
this skill is a method, not a drop-in component.
