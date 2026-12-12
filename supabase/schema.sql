-- ============================================================================
-- حانوت / Hanut — Supabase schema
-- Multi-vendor marketplace: merchants own shops, shoppers order across shops,
-- admin oversees commission and payouts.
--
-- Apply with:  supabase db push   (or paste into the SQL editor, in order)
-- Then:        supabase/seed.sql  (demo dataset, no accounts required)
--
-- What this file gives you
--  * tables for profiles, categories, shops (merchants), products, variants,
--    carts, orders, order items, payouts and reviews
--  * row-level security written for the rule "a merchant only touches their
--    own shop" — and for shoppers and admin
--  * triggers that stop owners promoting themselves, changing their own
--    commission, editing order money, or skipping order statuses
--  * place_order(...) and request_payout(...) RPCs that do the multi-shop work
--    in one transaction
--  * two dashboard views, both security_invoker so RLS still applies
--
-- Notes
--  * IDs are uuid. The demo seed uses fixed uuids derived from the app's ids so
--    seed.sql and the local demo share one dataset.
--  * profiles.id is meant to reference auth.users(id). The reference is left
--    out so seed.sql can load demo profiles without creating auth users first;
--    a trigger (below) creates a profile for every new auth user, and line
--    marked PROD turns the reference on once the demo rows are gone.
--  * Money is numeric(10,2), currency is EGP by default.
-- ============================================================================

-- pgcrypto is only needed for gen_random_uuid() on Postgres 12 and older;
-- Supabase has it, a plain Postgres 13+ does not need it.
do $$ begin
  create extension if not exists pgcrypto;
exception when others then
  raise notice 'pgcrypto not installed; gen_random_uuid() comes from core';
end $$;

-- ---------------------------------------------------------------- enums ----
do $$ begin
  create type user_role as enum ('shopper', 'merchant', 'admin');
exception when duplicate_object then null; end $$;
do $$ begin
  create type merchant_status as enum ('pending', 'active', 'suspended');
exception when duplicate_object then null; end $$;
do $$ begin
  create type product_status as enum ('active', 'draft');
exception when duplicate_object then null; end $$;
do $$ begin
  create type order_status as enum ('pending', 'confirmed', 'shipped', 'delivered', 'cancelled');
exception when duplicate_object then null; end $$;
do $$ begin
  create type payout_status as enum ('processing', 'paid');
exception when duplicate_object then null; end $$;
do $$ begin
  create type payment_method as enum ('card', 'wallet', 'cod');
exception when duplicate_object then null; end $$;

-- ------------------------------------------------------------- profiles ----
create table if not exists public.profiles (
  id uuid primary key default gen_random_uuid(),   -- PROD: references auth.users(id) on delete cascade
  full_name text not null default '',
  phone text,
  role user_role not null default 'shopper',
  created_at timestamptz not null default now()
);

-- ----------------------------------------------------------- categories ----
create table if not exists public.categories (
  id uuid primary key default gen_random_uuid(),
  slug text unique not null,
  name_ar text not null,
  name_en text not null,
  motif text,
  position int not null default 0
);

-- ------------------------------------------------------------ merchants ----
create table if not exists public.merchants (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  slug text unique not null,
  name_ar text not null,
  name_en text not null,
  tagline_ar text default '',
  tagline_en text default '',
  about_ar text default '',
  about_en text default '',
  city_ar text default '',
  city_en text default '',
  letter text default '',
  tone int not null default 1 check (tone between 0 and 5),
  status merchant_status not null default 'pending',
  commission_rate numeric(5,2) not null default 12 check (commission_rate between 0 and 40),
  rating numeric(2,1) not null default 0 check (rating between 0 and 5),
  rating_count int not null default 0,
  shipping_fee numeric(10,2) not null default 50,
  free_shipping_over numeric(10,2) not null default 1000,
  shipping_days text default '2–4 working days',
  returns_days int not null default 14,
  joined_at date not null default current_date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists merchants_status_idx on public.merchants (status);
create index if not exists merchants_owner_idx on public.merchants (owner_id);

-- ------------------------------------------------------------- products ----
create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  merchant_id uuid not null references public.merchants(id) on delete cascade,
  category_id uuid references public.categories(id) on delete set null,
  slug text not null,
  title_ar text not null,
  title_en text not null default '',
  description_ar text default '',
  description_en text default '',
  price numeric(10,2) not null check (price >= 0),
  compare_at_price numeric(10,2),
  currency text not null default 'EGP',
  status product_status not null default 'active',
  -- file name in the app's public/products folder, or a full storage URL
  image text not null default '',
  motif text not null default 'bowl',
  tone int not null default 1,
  rating numeric(2,1) not null default 0,
  rating_count int not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (merchant_id, slug)
);
create index if not exists products_merchant_idx on public.products (merchant_id);
create index if not exists products_category_idx on public.products (category_id);
create index if not exists products_status_idx on public.products (status);

-- Existing projects: add the photo column without a rebuild.
alter table public.products add column if not exists image text not null default '';
alter table public.products add column if not exists updated_at timestamptz not null default now();
alter table public.merchants add column if not exists updated_at timestamptz not null default now();

create table if not exists public.product_variants (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete cascade,
  label_ar text not null default '',
  label_en text not null default '',
  sku text not null,
  price numeric(10,2) not null check (price >= 0),
  stock int not null default 0 check (stock >= 0),
  position int not null default 0,
  unique (product_id, sku)
);
create index if not exists variants_product_idx on public.product_variants (product_id);

-- ---------------------------------------------------------------- carts ----
create table if not exists public.carts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references public.profiles(id) on delete cascade,
  status text not null default 'open',
  created_at timestamptz not null default now()
);
create table if not exists public.cart_items (
  id uuid primary key default gen_random_uuid(),
  cart_id uuid not null references public.carts(id) on delete cascade,
  variant_id uuid not null references public.product_variants(id) on delete cascade,
  qty int not null check (qty > 0),
  unique (cart_id, variant_id)
);

-- --------------------------------------------------------------- orders ----
-- Order numbers come from a sequence, so two shoppers checking out at the same
-- moment never collide on a number.
create sequence if not exists public.order_number_seq start 1001;

create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  number text unique not null,
  customer_id uuid references public.profiles(id) on delete set null,
  customer_name text not null,
  phone text not null,
  city text not null,
  address text not null,
  notes text default '',
  status order_status not null default 'pending',
  payment_method payment_method not null default 'card',
  payment_status text not null default 'pending' check (payment_status in ('paid', 'pending', 'refunded')),
  subtotal numeric(10,2) not null default 0,
  shipping_total numeric(10,2) not null default 0,
  total numeric(10,2) generated always as (subtotal + shipping_total) stored,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists orders_created_idx on public.orders (created_at desc);
create index if not exists orders_customer_idx on public.orders (customer_id);

create table if not exists public.order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  merchant_id uuid not null references public.merchants(id),
  product_id uuid references public.products(id) on delete set null,
  variant_id uuid references public.product_variants(id) on delete set null,
  title_ar text not null,
  title_en text not null default '',
  variant_label_ar text default '',
  variant_label_en text default '',
  unit_price numeric(10,2) not null check (unit_price >= 0),
  qty int not null check (qty > 0),
  line_total numeric(10,2) generated always as (unit_price * qty) stored,
  commission_rate numeric(5,2) not null,
  commission_amount numeric(10,2) generated always as (round(unit_price * qty * commission_rate / 100, 2)) stored,
  payout_status text not null default 'pending' check (payout_status in ('pending', 'paid'))
);
create index if not exists order_items_order_idx on public.order_items (order_id);
create index if not exists order_items_merchant_idx on public.order_items (merchant_id);

-- -------------------------------------------------------------- payouts ----
create table if not exists public.payouts (
  id uuid primary key default gen_random_uuid(),
  merchant_id uuid not null references public.merchants(id) on delete cascade,
  period_ar text default '',
  period_en text default '',
  gross numeric(10,2) not null default 0,
  commission numeric(10,2) not null default 0,
  net numeric(10,2) not null default 0,
  status payout_status not null default 'processing',
  requested_at timestamptz not null default now(),
  paid_at timestamptz
);
create index if not exists payouts_merchant_idx on public.payouts (merchant_id);

-- -------------------------------------------------------------- reviews ----
create table if not exists public.reviews (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete cascade,
  merchant_id uuid references public.merchants(id) on delete cascade,
  author_id uuid references public.profiles(id) on delete set null,
  author_name text not null default '',
  rating int not null check (rating between 1 and 5),
  body_ar text default '',
  body_en text default '',
  created_at timestamptz not null default now()
);
create index if not exists reviews_product_idx on public.reviews (product_id);
alter table public.reviews add column if not exists author_id uuid references public.profiles(id) on delete set null;

-- ============================================================================
-- Helpers
-- ============================================================================

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and role = 'admin');
$$;

create or replace function public.owns_merchant(p_merchant uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.merchants where id = p_merchant and owner_id = auth.uid());
$$;

create or replace function public.has_any_merchant()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.merchants where owner_id = auth.uid());
$$;

create or replace function public.touch_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists products_touch on public.products;
create trigger products_touch before update on public.products
for each row execute function public.touch_updated_at();
drop trigger if exists merchants_touch on public.merchants;
create trigger merchants_touch before update on public.merchants
for each row execute function public.touch_updated_at();
drop trigger if exists orders_touch on public.orders;
create trigger orders_touch before update on public.orders
for each row execute function public.touch_updated_at();

-- ---------------------------------------------------------- profile guard --
-- A shopper may edit their own name and phone, never their role. Only admin
-- (or a service-role call with no auth.uid()) may change roles.
create or replace function public.guard_profile_write()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  -- A security-definer routine (place_order, request_payout) runs as its owner:
  -- current_user differs from the client's session_user, and such platform code
  -- is allowed to write the platform fields.
  if current_user <> session_user then
    return new;
  end if;
  if auth.uid() is null or public.is_admin() then
    return new;
  end if;
  if tg_op = 'INSERT' then
    new.role := 'shopper';
    new.id := auth.uid();
    return new;
  end if;
  if new.role is distinct from old.role then
    raise exception 'role is set by the platform';
  end if;
  if new.id is distinct from old.id then
    raise exception 'profile id is fixed';
  end if;
  return new;
end;
$$;

drop trigger if exists profiles_guard on public.profiles;
create trigger profiles_guard before insert or update on public.profiles
for each row execute function public.guard_profile_write();

-- Every new auth user gets a profile row. Runs as the definer so it works
-- whatever the client is allowed to do.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, full_name, phone)
  values (new.id, coalesce(new.raw_user_meta_data->>'full_name', ''), new.raw_user_meta_data->>'phone')
  on conflict (id) do nothing;
  return new;
end;
$$;

do $q$ begin
  execute 'drop trigger if exists on_auth_user_created on auth.users';
  execute 'create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user()';
exception when others then
  raise notice 'skipped auth.users trigger (run as a role that owns auth.users): %', sqlerrm;
end $q$;

-- --------------------------------------------------------- merchant guard --
-- A merchant owner may edit shop details but never their own status, commission
-- rate or ownership. Only admin (or a service-role call) may do that.
create or replace function public.guard_merchant_write()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  -- A security-definer routine (place_order, request_payout) runs as its owner:
  -- current_user differs from the client's session_user, and such platform code
  -- is allowed to write the platform fields.
  if current_user <> session_user then
    return new;
  end if;
  if auth.uid() is null or public.is_admin() then
    return new;
  end if;
  if tg_op = 'INSERT' then
    -- applications always start pending, at the platform's default rate
    new.status := 'pending';
    new.commission_rate := coalesce(nullif(new.commission_rate, 0), 12);
    new.rating := 0;
    new.rating_count := 0;
    new.owner_id := auth.uid();
    return new;
  end if;
  if new.status is distinct from old.status then
    raise exception 'merchant cannot change its own status';
  end if;
  if new.commission_rate is distinct from old.commission_rate then
    raise exception 'merchant cannot change its own commission rate';
  end if;
  if new.owner_id is distinct from old.owner_id then
    raise exception 'merchant cannot change ownership';
  end if;
  if new.rating is distinct from old.rating or new.rating_count is distinct from old.rating_count then
    raise exception 'rating is calculated by the platform';
  end if;
  return new;
end;
$$;

drop trigger if exists merchants_guard on public.merchants;
create trigger merchants_guard before insert or update on public.merchants
for each row execute function public.guard_merchant_write();

-- ------------------------------------------------------------ order guard --
create or replace function public.can_touch_order(p_order uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_admin()
      or exists (select 1 from public.orders o where o.id = p_order and o.customer_id = auth.uid())
      or exists (
        select 1 from public.order_items oi
        join public.merchants m on m.id = oi.merchant_id
        where oi.order_id = p_order and m.owner_id = auth.uid()
      );
$$;

-- Status moves forward only. The shopper may cancel while the order is still
-- pending or confirmed; the merchant moves pending → confirmed → shipped →
-- delivered; admin may do anything. Amounts, the order number and payment
-- state are platform fields.
create or replace function public.guard_order_write()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_is_customer boolean := (auth.uid() is not null and auth.uid() = old.customer_id);
  v_is_merchant boolean;
begin
  -- A security-definer routine (place_order, request_payout) runs as its owner:
  -- current_user differs from the client's session_user, and such platform code
  -- is allowed to write the platform fields.
  if current_user <> session_user then
    return new;
  end if;
  if auth.uid() is null or public.is_admin() then
    return new;
  end if;
  if new.number is distinct from old.number
     or new.customer_id is distinct from old.customer_id
     or new.subtotal is distinct from old.subtotal
     or new.shipping_total is distinct from old.shipping_total
     or new.payment_status is distinct from old.payment_status
     or new.payment_method is distinct from old.payment_method then
    raise exception 'order amounts, number and payment state are set by the platform';
  end if;
  if new.status is distinct from old.status then
    if v_is_customer and new.status = 'cancelled' and old.status in ('pending', 'confirmed') then
      return new;
    end if;
    select exists (
      select 1 from public.order_items oi
      join public.merchants m on m.id = oi.merchant_id
      where oi.order_id = old.id and m.owner_id = auth.uid()
    ) into v_is_merchant;
    if v_is_merchant then
      if (old.status, new.status) in (
        ('pending', 'confirmed'), ('confirmed', 'shipped'), ('shipped', 'delivered'),
        ('pending', 'cancelled'), ('confirmed', 'cancelled')
      ) then
        return new;
      end if;
      raise exception 'order cannot move from % to %', old.status, new.status;
    end if;
    raise exception 'not allowed to change this order';
  end if;
  return new;
end;
$$;

drop trigger if exists orders_guard on public.orders;
create trigger orders_guard before update on public.orders
for each row execute function public.guard_order_write();

-- ============================================================================
-- Row level security
-- ============================================================================
alter table public.profiles          enable row level security;
alter table public.categories        enable row level security;
alter table public.merchants         enable row level security;
alter table public.products          enable row level security;
alter table public.product_variants  enable row level security;
alter table public.carts             enable row level security;
alter table public.cart_items        enable row level security;
alter table public.orders            enable row level security;
alter table public.order_items       enable row level security;
alter table public.payouts           enable row level security;
alter table public.reviews           enable row level security;

-- profiles: you see yourself; admin sees everyone
drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select
  using (id = auth.uid() or public.is_admin());
drop policy if exists profiles_update_self on public.profiles;
create policy profiles_update_self on public.profiles for update
  using (id = auth.uid()) with check (id = auth.uid());
drop policy if exists profiles_insert_self on public.profiles;
create policy profiles_insert_self on public.profiles for insert
  with check (id = auth.uid());
drop policy if exists profiles_admin_all on public.profiles;
create policy profiles_admin_all on public.profiles for all
  using (public.is_admin()) with check (public.is_admin());

-- categories: public read, admin write
drop policy if exists categories_read on public.categories;
create policy categories_read on public.categories for select using (true);
drop policy if exists categories_admin on public.categories;
create policy categories_admin on public.categories for all
  using (public.is_admin()) with check (public.is_admin());

-- merchants: everyone reads active shops; an owner reads their own; admin all
drop policy if exists merchants_public_read on public.merchants;
create policy merchants_public_read on public.merchants for select
  using (status = 'active' or owner_id = auth.uid() or public.is_admin());
drop policy if exists merchants_apply on public.merchants;
create policy merchants_apply on public.merchants for insert to authenticated
  with check (owner_id = auth.uid() and status = 'pending');
drop policy if exists merchants_admin_insert on public.merchants;
create policy merchants_admin_insert on public.merchants for insert
  with check (public.is_admin());
drop policy if exists merchants_owner_update on public.merchants;
create policy merchants_owner_update on public.merchants for update
  using (owner_id = auth.uid() or public.is_admin())
  with check (owner_id = auth.uid() or public.is_admin());
drop policy if exists merchants_admin_delete on public.merchants;
create policy merchants_admin_delete on public.merchants for delete
  using (public.is_admin());

-- products: shoppers read active products of active shops; an owner reads and
-- writes only their own shop's rows; admin reads and writes everything
drop policy if exists products_public_read on public.products;
create policy products_public_read on public.products for select
  using (
    public.is_admin()
    or exists (
      select 1 from public.merchants m
      where m.id = products.merchant_id
        and (m.owner_id = auth.uid() or m.status = 'active')
    )
  );
drop policy if exists products_owner_write on public.products;
create policy products_owner_write on public.products for all
  using (public.owns_merchant(merchant_id) or public.is_admin())
  with check (public.owns_merchant(merchant_id) or public.is_admin());

-- variants follow their product's merchant
drop policy if exists variants_read on public.product_variants;
create policy variants_read on public.product_variants for select
  using (exists (
    select 1 from public.products p join public.merchants m on m.id = p.merchant_id
    where p.id = product_variants.product_id
      and (m.status = 'active' or m.owner_id = auth.uid() or public.is_admin())
  ));
drop policy if exists variants_write on public.product_variants;
create policy variants_write on public.product_variants for all
  using (exists (
    select 1 from public.products p
    where p.id = product_variants.product_id and (public.owns_merchant(p.merchant_id) or public.is_admin())
  ))
  with check (exists (
    select 1 from public.products p
    where p.id = product_variants.product_id and (public.owns_merchant(p.merchant_id) or public.is_admin())
  ));

-- carts belong to one shopper
drop policy if exists carts_own on public.carts;
create policy carts_own on public.carts for all
  using (user_id = auth.uid() or public.is_admin())
  with check (user_id = auth.uid());
drop policy if exists cart_items_own on public.cart_items;
create policy cart_items_own on public.cart_items for all
  using (exists (select 1 from public.carts c where c.id = cart_items.cart_id and c.user_id = auth.uid()))
  with check (exists (select 1 from public.carts c where c.id = cart_items.cart_id and c.user_id = auth.uid()));

-- orders: the customer, the merchants inside it, or admin
drop policy if exists orders_read on public.orders;
create policy orders_read on public.orders for select using (public.can_touch_order(id));
drop policy if exists orders_insert on public.orders;
create policy orders_insert on public.orders for insert
  with check (customer_id = auth.uid() or customer_id is null);
drop policy if exists orders_update on public.orders;
create policy orders_update on public.orders for update
  using (public.can_touch_order(id)) with check (public.can_touch_order(id));

drop policy if exists order_items_read on public.order_items;
create policy order_items_read on public.order_items for select
  using (public.can_touch_order(order_id));
drop policy if exists order_items_merchant_update on public.order_items;
create policy order_items_merchant_update on public.order_items for update
  using (public.owns_merchant(merchant_id) or public.is_admin())
  with check (public.owns_merchant(merchant_id) or public.is_admin());

-- payouts: a merchant reads their own, admin reads and writes all. Rows are
-- created by request_payout(...) so the amounts cannot be typed in by hand.
drop policy if exists payouts_read on public.payouts;
create policy payouts_read on public.payouts for select
  using (public.owns_merchant(merchant_id) or public.is_admin());
drop policy if exists payouts_request on public.payouts;
drop policy if exists payouts_admin_update on public.payouts;
create policy payouts_admin_update on public.payouts for update
  using (public.is_admin()) with check (public.is_admin());

-- reviews: public read; a signed-in shopper writes their own and only their own
drop policy if exists reviews_read on public.reviews;
create policy reviews_read on public.reviews for select using (true);
drop policy if exists reviews_insert on public.reviews;
create policy reviews_insert on public.reviews for insert to authenticated
  with check (author_id = auth.uid());
drop policy if exists reviews_update_own on public.reviews;
create policy reviews_update_own on public.reviews for update to authenticated
  using (author_id = auth.uid()) with check (author_id = auth.uid());
drop policy if exists reviews_delete_own on public.reviews;
create policy reviews_delete_own on public.reviews for delete to authenticated
  using (author_id = auth.uid() or public.is_admin());

-- ============================================================================
-- place_order: one atomic call for a multi-vendor checkout.
-- Items are [{ "variant_id": uuid, "qty": int }]. Commission is copied from
-- each merchant at the moment of the order so later rate changes do not
-- rewrite history. Shipping is charged once per shop, against that shop's
-- subtotal. Payment state starts 'pending' for every method: a real payment
-- provider's webhook (service role) is what marks an order paid.
-- ============================================================================
create or replace function public.place_order(
  p_customer_name text,
  p_phone text,
  p_city text,
  p_address text,
  p_notes text,
  p_payment_method payment_method,
  p_items jsonb
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_order uuid := gen_random_uuid();
  v_number text;
  v_item record;
  v_merchant merchants%rowtype;
  v_subtotal numeric(10,2) := 0;
  v_shipping numeric(10,2) := 0;
  v_shop_totals jsonb := '{}'::jsonb;
  v_lines jsonb := '[]'::jsonb;
begin
  if p_items is null or jsonb_array_length(p_items) = 0 then
    raise exception 'order needs at least one item';
  end if;
  if coalesce(trim(p_customer_name), '') = '' or coalesce(trim(p_phone), '') = ''
     or coalesce(trim(p_city), '') = '' or coalesce(trim(p_address), '') = '' then
    raise exception 'delivery details are incomplete';
  end if;

  -- Pass 1: lock each variant while it is checked, and work out the money.
  -- Shipping is charged once per shop, against that shop's own subtotal.
  for v_item in
    select v.id as variant_id, v.price, v.label_ar, v.label_en, v.stock,
           p.id as product_id, p.title_ar, p.title_en, p.merchant_id,
           (item->>'qty')::int as qty
    from jsonb_array_elements(p_items) as item
    join public.product_variants v on v.id = (item->>'variant_id')::uuid
    join public.products p on p.id = v.product_id
    where p.status = 'active'
    order by v.id
    for update of v
  loop
    if v_item.qty is null or v_item.qty < 1 then
      raise exception 'invalid quantity';
    end if;
    select * into v_merchant from public.merchants where id = v_item.merchant_id;
    if v_merchant.status <> 'active' then
      raise exception 'shop % is not taking orders', v_merchant.name_ar;
    end if;
    if v_item.stock < v_item.qty then
      raise exception 'not enough stock for %', v_item.title_ar;
    end if;

    v_subtotal := v_subtotal + v_item.price * v_item.qty;
    v_shop_totals := jsonb_set(
      v_shop_totals,
      array[v_item.merchant_id::text],
      to_jsonb(coalesce((v_shop_totals->>v_item.merchant_id::text)::numeric, 0) + v_item.price * v_item.qty)
    );
    v_lines := v_lines || jsonb_build_object(
      'variant_id', v_item.variant_id, 'merchant_id', v_item.merchant_id, 'product_id', v_item.product_id,
      'title_ar', v_item.title_ar, 'title_en', v_item.title_en,
      'label_ar', v_item.label_ar, 'label_en', v_item.label_en,
      'price', v_item.price, 'qty', v_item.qty, 'commission_rate', v_merchant.commission_rate
    );
  end loop;

  -- Every requested line must have been found; otherwise the cart holds
  -- something that is no longer for sale and the whole order is refused.
  if jsonb_array_length(v_lines) <> jsonb_array_length(p_items) then
    raise exception 'one or more items are no longer available';
  end if;

  select coalesce(sum(case when (e.value)::numeric >= m.free_shipping_over then 0 else m.shipping_fee end), 0)
    into v_shipping
  from jsonb_each_text(v_shop_totals) e
  join public.merchants m on m.id = e.key::uuid;

  v_number := 'HN-' || nextval('public.order_number_seq');

  -- Payment starts 'pending' for every method: only a payment provider's
  -- webhook (service role) marks an order paid.
  insert into public.orders (id, number, customer_id, customer_name, phone, city, address, notes,
                             payment_method, payment_status, subtotal, shipping_total)
  values (v_order, v_number, auth.uid(), p_customer_name, p_phone, p_city, p_address, coalesce(p_notes, ''),
          p_payment_method, 'pending', v_subtotal, v_shipping);

  -- Pass 2: write the lines and take the stock.
  for v_item in
    select * from jsonb_to_recordset(v_lines)
      as x(variant_id uuid, merchant_id uuid, product_id uuid, title_ar text, title_en text,
           label_ar text, label_en text, price numeric, qty int, commission_rate numeric)
  loop
    insert into public.order_items (order_id, merchant_id, product_id, variant_id, title_ar, title_en,
                                    variant_label_ar, variant_label_en, unit_price, qty, commission_rate)
    values (v_order, v_item.merchant_id, v_item.product_id, v_item.variant_id, v_item.title_ar, v_item.title_en,
            v_item.label_ar, v_item.label_en, v_item.price, v_item.qty, v_item.commission_rate);

    update public.product_variants set stock = stock - v_item.qty where id = v_item.variant_id;
  end loop;

  return v_order;
end;
$$;

revoke all on function public.place_order(text, text, text, text, text, payment_method, jsonb) from public;
grant execute on function public.place_order(text, text, text, text, text, payment_method, jsonb) to anon, authenticated;

-- ============================================================================
-- request_payout: the merchant asks for what the platform already owes them.
-- Amounts come from delivered, unpaid order items — never from the client.
-- ============================================================================
create or replace function public.request_payout(p_merchant uuid)
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_gross numeric(10,2);
  v_commission numeric(10,2);
  v_id uuid;
begin
  if not (public.owns_merchant(p_merchant) or public.is_admin()) then
    raise exception 'not your shop';
  end if;

  perform 1
  from public.order_items oi
  join public.orders o on o.id = oi.order_id
  where oi.merchant_id = p_merchant and o.status = 'delivered' and oi.payout_status = 'pending'
  for update of oi;

  select coalesce(sum(oi.line_total), 0), coalesce(sum(oi.commission_amount), 0)
    into v_gross, v_commission
  from public.order_items oi
  join public.orders o on o.id = oi.order_id
  where oi.merchant_id = p_merchant and o.status = 'delivered' and oi.payout_status = 'pending';

  if v_gross <= 0 then
    raise exception 'nothing to pay out yet';
  end if;

  insert into public.payouts (merchant_id, period_ar, period_en, gross, commission, net, status)
  values (p_merchant, 'فترة حالية', 'Current period', v_gross, v_commission, v_gross - v_commission, 'processing')
  returning id into v_id;

  update public.order_items oi
     set payout_status = 'paid'
    from public.orders o
   where o.id = oi.order_id
     and oi.merchant_id = p_merchant
     and o.status = 'delivered'
     and oi.payout_status = 'pending';

  return v_id;
end;
$$;

revoke all on function public.request_payout(uuid) from public;
grant execute on function public.request_payout(uuid) to authenticated;

-- ============================================================================
-- Views used by the dashboards. security_invoker keeps RLS in force: a merchant
-- sees their own numbers, admin sees the platform.
-- ============================================================================
create or replace view public.merchant_sales with (security_invoker = true) as
select m.id as merchant_id,
       coalesce(sum(oi.line_total) filter (where o.status <> 'cancelled'), 0) as gross,
       coalesce(sum(oi.commission_amount) filter (where o.status <> 'cancelled'), 0) as commission,
       coalesce(sum(oi.line_total - oi.commission_amount) filter (where o.status <> 'cancelled'), 0) as net,
       count(distinct oi.order_id) filter (where o.status <> 'cancelled') as orders,
       coalesce(sum(oi.qty) filter (where o.status <> 'cancelled'), 0) as units
from public.merchants m
left join public.order_items oi on oi.merchant_id = m.id
left join public.orders o on o.id = oi.order_id
where public.owns_merchant(m.id) or public.is_admin()
group by m.id;

create or replace view public.platform_summary with (security_invoker = true) as
select coalesce(sum(oi.line_total), 0) as gmv,
       coalesce(sum(oi.commission_amount), 0) as commission,
       count(distinct o.id) as orders,
       count(distinct oi.merchant_id) as merchants
from public.orders o
join public.order_items oi on oi.order_id = o.id
where o.status <> 'cancelled';

-- ============================================================================
-- Grants. Supabase already gives anon and authenticated access to the public
-- schema; these lines make a plain Postgres project behave the same way. RLS
-- above is what actually decides who sees which row.
-- ============================================================================
grant usage on schema public to anon, authenticated;
grant select on all tables in schema public to anon, authenticated;
grant insert, update, delete on all tables in schema public to authenticated;
grant usage, select on all sequences in schema public to anon, authenticated;

-- ============================================================================
-- Product photos (optional). The demo ships its photos in the repository, so
-- nothing here is required for the app to run. If you want merchants to upload
-- their own, this bucket lets each one write only inside their shop's folder.
-- ============================================================================
do $q$ begin
  if to_regclass('storage.objects') is not null then
    insert into storage.buckets (id, name, public)
    values ('product-images', 'product-images', true)
    on conflict (id) do nothing;
    execute 'drop policy if exists product_images_read on storage.objects';
    execute 'create policy product_images_read on storage.objects for select using (bucket_id = ''product-images'')';
    execute 'drop policy if exists product_images_write on storage.objects';
    execute $p$create policy product_images_write on storage.objects for insert to authenticated
      with check (bucket_id = 'product-images' and (storage.foldername(name))[1] in (
        select id::text from public.merchants where owner_id = auth.uid()
      ))$p$;
  end if;
exception when others then
  raise notice 'skipped storage policies: %', sqlerrm;
end $q$;
