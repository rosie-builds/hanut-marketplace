# حانوت · Hanut

A multi-vendor marketplace in the shape of Nazmly: merchants open their own shop, run it from a dashboard, and shoppers buy across all of them in one cart. Arabic RTL first, English switch, Supabase-ready schema, demo payments.

![Home](docs/screenshots/home-ar.png)

## The visual direction, in one line

**A printed souq ledger**: pine ink on sage paper, saffron stamps, ticket-stub receipts with notched edges, tabular figures and mono meta labels — deliberately not the graphite/indigo editorial look of the courses platform, and not the cream template look of the old sites.

## What is in the build

**Shopper**
- Real product photography on every card and product page (24 photos, licensed and credited — see `docs/IMAGE-CREDITS.md`)
- Home with hero, categories, picked products, shop strip and a worked "one order, three shops" receipt
- Market with category, shop, price and stock filters plus sorting
- Shop storefront with products, about and shipping/returns tabs
- Product page with variants, stock, quantity, reviews, related items
- Cart that splits by shop, with per-shop shipping and free-shipping thresholds
- Checkout with delivery details, three payment methods (demo) and a split summary
- Order confirmation with one block per merchant

**Merchant hub** (`/dashboard`, sign in as the merchant persona)
- Overview: sales, orders, average order, commission, 14-day chart, recent orders, low stock, best sellers, available balance
- Products: list, search, create/edit with variants (label, SKU, price, stock), publish/draft, delete
- Orders: status tabs, order detail with line items, commission and net, status moves (confirm → ship → deliver) and cancel
- Payouts: available vs awaiting delivery, commission, payout history, request payout
- Settings: shop identity, copy, city, shipping fee, free-shipping threshold, return window

**Admin** (`/admin`)
- Overview: GMV, commission, active merchants, orders, 14-day chart, pending shop applications (approve/reject), biggest shops
- Merchants: every shop with products, sales, editable commission rate, activate/suspend
- Orders: every order on the platform with its merchants and commission
- Payouts: commission per shop, payout ledger, mark paid

**Demo sign-in** at `/login` — pick a card, no passwords:

| Role | Account | What you see |
| --- | --- | --- |
| Shopper | سلمى منصور · 0100 000 0001 | the market, cart, checkout, orders |
| Merchant | نور الشريف · 0100 000 0002 | the بيت الطين shop: products, orders, payouts, settings |
| Platform admin | إدارة حانوت · 0100 000 0003 | every shop, order, commission and payout |

## Run it

```bash
npm install
npm run dev        # http://127.0.0.1:5178
npm run build      # production build in dist/
npm run seed:sql   # regenerate supabase/seed.sql from src/data/seed.ts
```

The demo persists to `localStorage` (`hanut.demo.db.v1`). Clear it, or call `resetDemo()`, to get the seed back.

## Screens

| Market | Product |
| --- | --- |
| ![Market](docs/screenshots/market-ar.png) | ![Product](docs/screenshots/product-ar.png) |

| Merchant hub | Admin |
| --- | --- |
| ![Merchant hub](docs/screenshots/merchant-hub.png) | ![Admin](docs/screenshots/admin.png) |

English (LTR) switch: ![English](docs/screenshots/market-en.png)

## Data

`src/data/seed.ts` is the single source of truth for the demo: 7 shops (one pending application), 24 products with variants and stock, 54 orders across the last 30 days, payouts and reviews. All names, phones and orders are invented.

Money is EGP. Commission is per shop (8–15%, default 12%) and is copied onto each order line at the moment of the order, so changing a rate never rewrites history.

Product photos live in `public/products/` and each product row carries the file name (`p-kubaya.jpg`). A product with no photo falls back to the generated SVG art in `src/components/art.tsx`, so the marketplace still works with an empty image folder.

## Supabase — demo data or a real database

The app has one data layer with two engines behind it:

| | Local demo | Live database |
| --- | --- | --- |
| When | `VITE_SUPABASE_URL` / `VITE_SUPABASE_ANON_KEY` are **not** set | both are set |
| Data | `src/data/seed.ts` in `localStorage` | Postgres through Supabase |
| Sign-in | pick a persona card | email + password (Supabase Auth) |
| Writes | in the browser | RLS-checked rows on the server |

Nothing else changes: the pages, the design and the demo payment flow are the same in both modes.

**Turning it on**

1. Create a Supabase project.
2. Run `supabase/schema.sql` in the SQL editor — tables, enums, RLS policies, triggers, `place_order`, `request_payout` and the dashboard views.
3. Run `supabase/seed.sql` — the same demo dataset, with fixed uuids so demo ids and database ids match.
4. Set the two variables and rebuild:

```bash
cp .env.example .env      # or set them in your host's dashboard
# VITE_SUPABASE_URL=https://xxxx.supabase.co
# VITE_SUPABASE_ANON_KEY=eyJ...
npm run build
```

Only the anon key goes in the browser. It is safe to ship: row-level security decides what a session may read or write. The client library is loaded only when the keys exist, so the demo build never downloads it.

**Where the switch lives**

- `src/config.ts` — reads the two variables.
- `src/data/remote.ts` — the Supabase engine: `loadSnapshot()` (one read of everything the session may see), `placeOrder()` (calls the `place_order` RPC), and the write helpers.
- `src/data/store.tsx` — picks the engine, keeps the cart locally in both modes, and exposes the same actions to every page.
- `supabase/schema.sql` — the database side.

**What the database enforces**

- A merchant reads and writes only their own shop's rows: products, variants, orders, payouts. They cannot change their own status, commission rate or ownership — a trigger refuses it, and only admin can.
- A shopper sees the public catalogue (active shops and their active products) plus their own orders. They cannot raise their own role to admin, edit an order's money, or mark their own order delivered.
- Order status only moves forward: pending → confirmed → shipped → delivered. A shopper may cancel while it is still pending or confirmed; a merchant may cancel before shipping.
- `place_order` does the multi-shop checkout in one transaction: locks the variants, refuses an oversell, copies each shop's commission onto the line, charges shipping once per shop, and starts payment as `pending`. A real payment provider's webhook (service role) is what marks an order paid.
- `request_payout` works out the amount from delivered, unpaid order items, so a merchant cannot type their own payout figure.
- `merchant_sales` and `platform_summary` are `security_invoker` views, so a merchant sees their own numbers and admin sees the platform.

The schema was applied to a real Postgres 16 database and exercised as `anon`, a shopper, a merchant and an admin — catalogue visibility, commission and status guards, oversell, order status moves, payouts and review ownership all behave as above.

## Product photos

`docs/IMAGE-CREDITS.md` lists the photographer, photo page and licence of all 24 photos. They are Pexels photos (free to use commercially, no attribution required) and are illustrative: replace them with each merchant's own photos before launch.

## Payments

`src/config.ts` holds the payment switch. It ships as `provider: 'demo', live: false`: the checkout shows card / wallet / cash-on-delivery, marks non-COD orders paid in the demo store, and charges nothing. No merchant keys are included and none are invented. A real provider needs the account owner's keys plus a server-side webhook.

## Stack and layout

- React 18 + TypeScript + Vite, React Router
- Hand-written CSS design system (`src/styles.css`), no UI kit; logical properties so RTL and LTR share one stylesheet
- El Messiri + IBM Plex Sans Arabic for Arabic, Space Grotesk + Inter for English, self-hosted woff2 in `public/fonts`
- Product and shop artwork is generated SVG (`src/components/art.tsx`) so the demo needs no external images
- `src/data/` — types, seed, selectors, store (state, actions, demo persistence)
- `src/pages/` — shopper pages, `dashboard/`, `admin/`
- `scripts/shoot.mjs` — Puppeteer pass that walks the whole app and saves screenshots (the ones in this README)
