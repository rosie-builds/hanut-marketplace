/**
 * Supabase data access for حانوت / Hanut.
 *
 * The app runs on the local demo store when no keys are set. As soon as
 * VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY exist, this module takes over:
 * every read and write below goes through PostgREST with the shopper's own
 * session, so the row-level security policies in supabase/schema.sql decide
 * what each person may see and change.
 *
 * Only the anon key belongs in the browser. It is safe to ship: it carries no
 * privileges beyond what RLS grants the current session.
 */
import type { SupabaseClient } from '@supabase/supabase-js'
import { config } from '../config'
import type {
  Category, Database, Merchant, MerchantStatus, Motif, Order, OrderStatus, Payout, Product,
  ProductStatus, Review, User, Variant,
} from './types'
import type { PlaceOrderInput, ProductDraft } from './store'

export type Client = SupabaseClient

export function supabaseEnabled() {
  return Boolean(config.supabase.url && config.supabase.anonKey)
}

let cached: Client | null = null

/* The client library is loaded only when keys are configured, so the demo
   build never downloads it. */
export async function supabaseClient(): Promise<Client> {
  if (cached) return cached
  const { createClient } = await import('@supabase/supabase-js')
  cached = createClient(config.supabase.url, config.supabase.anonKey, {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
  })
  return cached
}

/* ------------------------------------------------------------------ rows -- */

type Row = Record<string, any>

const merchant = (r: Row): Merchant => ({
  id: r.id, ownerId: r.owner_id, slug: r.slug,
  nameAr: r.name_ar, nameEn: r.name_en, taglineAr: r.tagline_ar ?? '', taglineEn: r.tagline_en ?? '',
  aboutAr: r.about_ar ?? '', aboutEn: r.about_en ?? '', cityAr: r.city_ar ?? '', cityEn: r.city_en ?? '',
  letter: r.letter ?? '', tone: r.tone ?? 1, status: r.status, commissionRate: Number(r.commission_rate),
  rating: Number(r.rating), ratingCount: r.rating_count, joinedAt: r.joined_at,
  shippingFee: Number(r.shipping_fee), freeShippingOver: Number(r.free_shipping_over),
  shippingDays: r.shipping_days ?? '', returnsDays: r.returns_days,
})

const category = (r: Row): Category => ({
  id: r.id, slug: r.slug, nameAr: r.name_ar, nameEn: r.name_en, motif: (r.motif ?? 'bowl') as Motif,
})

const product = (r: Row): Product => ({
  id: r.id, merchantId: r.merchant_id, categoryId: r.category_id, slug: r.slug,
  titleAr: r.title_ar, titleEn: r.title_en, descAr: r.description_ar ?? '', descEn: r.description_en ?? '',
  price: Number(r.price), compareAt: r.compare_at_price === null ? null : Number(r.compare_at_price),
  status: r.status as ProductStatus, image: r.image || undefined, motif: (r.motif ?? 'bowl') as Motif,
  tone: r.tone ?? 1, rating: Number(r.rating), ratingCount: r.rating_count,
  createdAt: (r.created_at ?? '').slice(0, 10),
})

const variant = (r: Row): Variant => ({
  id: r.id, productId: r.product_id, labelAr: r.label_ar ?? '', labelEn: r.label_en ?? '',
  sku: r.sku, price: Number(r.price), stock: r.stock,
})

const orderItem = (r: Row) => ({
  id: r.id, orderId: r.order_id, merchantId: r.merchant_id, productId: r.product_id ?? '',
  variantId: r.variant_id ?? '', titleAr: r.title_ar, titleEn: r.title_en ?? '',
  variantAr: r.variant_label_ar ?? '', variantEn: r.variant_label_en ?? '',
  unitPrice: Number(r.unit_price), qty: r.qty, lineTotal: Number(r.line_total),
  commissionRate: Number(r.commission_rate), commissionAmount: Number(r.commission_amount),
  payoutStatus: r.payout_status as 'pending' | 'paid',
})

const order = (r: Row, items: ReturnType<typeof orderItem>[]): Order => ({
  id: r.id, number: r.number, customerName: r.customer_name, phone: r.phone, city: r.city,
  address: r.address, notes: r.notes ?? '', createdAt: r.created_at, status: r.status as OrderStatus,
  paymentMethod: r.payment_method, paymentStatus: r.payment_status,
  shippingTotal: Number(r.shipping_total), subtotal: Number(r.subtotal), total: Number(r.total),
  items: items.filter(i => i.orderId === r.id),
})

const payout = (r: Row): Payout => ({
  id: r.id, merchantId: r.merchant_id, periodAr: r.period_ar ?? '', periodEn: r.period_en ?? '',
  gross: Number(r.gross), commission: Number(r.commission), net: Number(r.net),
  status: r.status, requestedAt: r.requested_at, paidAt: r.paid_at,
})

const review = (r: Row): Review => ({
  id: r.id, productId: r.product_id, merchantId: r.merchant_id ?? '', author: r.author_name ?? '',
  rating: r.rating, bodyAr: r.body_ar ?? '', bodyEn: r.body_en ?? '', createdAt: r.created_at,
})

function fail(what: string, error: { message?: string } | null): never {
  throw new Error(`${what}: ${error?.message ?? 'unknown error'}`)
}

/* ------------------------------------------------------------------ read -- */

export interface RemoteSnapshot {
  db: Database
  sessionUserId: string | null
  email: string | null
}

/**
 * One snapshot of everything the current session may read. RLS is the filter:
 * a shopper gets the public catalogue, a merchant also gets their own shop's
 * drafts and orders, an admin gets everything.
 */
export async function loadSnapshot(client: Client, cart: Database['cart']): Promise<RemoteSnapshot> {
  const { data: auth } = await client.auth.getUser()
  const uid = auth?.user?.id ?? null

  const [cats, merchants, products, variants, orders, items, payouts, reviews, profiles] = await Promise.all([
    client.from('categories').select('*').order('position'),
    client.from('merchants').select('*').order('joined_at', { ascending: false }),
    client.from('products').select('*').order('created_at', { ascending: false }),
    client.from('product_variants').select('*'),
    client.from('orders').select('*').order('created_at', { ascending: false }).limit(400),
    client.from('order_items').select('*'),
    client.from('payouts').select('*').order('requested_at', { ascending: false }),
    client.from('reviews').select('*').order('created_at', { ascending: false }),
    client.from('profiles').select('*'),
  ])
  for (const r of [cats, merchants, products, variants, orders, items, payouts, reviews, profiles]) {
    if (r.error) fail('load', r.error)
  }

  const merchantsOut = (merchants.data ?? []).map(merchant)
  const users: User[] = (profiles.data ?? []).map((p: Row) => ({
    id: p.id, nameAr: p.full_name || '', nameEn: p.full_name || '', phone: p.phone ?? '',
    role: p.role, merchantId: merchantsOut.find(m => m.ownerId === p.id)?.id,
  }))
  const itemRows = (items.data ?? []).map(orderItem)

  return {
    sessionUserId: uid,
    email: auth?.user?.email ?? null,
    db: {
      version: 1,
      users,
      merchants: merchantsOut,
      categories: (cats.data ?? []).map(category),
      products: (products.data ?? []).map(product),
      variants: (variants.data ?? []).map(variant),
      orders: (orders.data ?? []).map((o: Row) => order(o, itemRows)),
      payouts: (payouts.data ?? []).map(payout),
      reviews: (reviews.data ?? []).map(review),
      cart,
      sessionUserId: uid,
    },
  }
}

/* ---------------------------------------------------------------- writes -- */

export async function placeOrder(client: Client, input: PlaceOrderInput, cart: Database['cart']): Promise<Order> {
  const { data, error } = await client.rpc('place_order', {
    p_customer_name: input.customerName,
    p_phone: input.phone,
    p_city: input.city,
    p_address: input.address,
    p_notes: input.notes,
    p_payment_method: input.paymentMethod,
    p_items: cart.map(l => ({ variant_id: l.variantId, qty: l.qty })),
  })
  if (error) fail('place order', error)
  const id = data as unknown as string
  const [{ data: row, error: e1 }, { data: items, error: e2 }] = await Promise.all([
    client.from('orders').select('*').eq('id', id).single(),
    client.from('order_items').select('*').eq('order_id', id),
  ])
  if (e1) fail('read order', e1)
  if (e2) fail('read order items', e2)
  return order(row as Row, (items ?? []).map(orderItem))
}

const slugify = (s: string) =>
  s.toLowerCase().normalize('NFKD').replace(/[^a-z0-9\s-]/g, '').trim().replace(/\s+/g, '-').slice(0, 48)

export async function saveProduct(client: Client, draft: ProductDraft): Promise<void> {
  const base = {
    merchant_id: draft.merchantId,
    category_id: draft.categoryId || null,
    title_ar: draft.titleAr,
    title_en: draft.titleEn || draft.titleAr,
    description_ar: draft.descAr,
    description_en: draft.descEn || draft.descAr,
    price: draft.price,
    compare_at_price: draft.compareAt,
    status: draft.status,
    image: draft.image ?? '',
    motif: draft.motif,
    tone: draft.tone,
  }
  let id = draft.id
  if (id) {
    const { error } = await client.from('products').update(base).eq('id', id)
    if (error) fail('save product', error)
  } else {
    const slug = `${slugify(draft.titleEn || 'item')}-${Date.now().toString(36)}`
    const { data, error } = await client.from('products').insert({ ...base, slug }).select('id').single()
    if (error) fail('create product', error)
    id = (data as Row).id
  }
  const rows = draft.variants.map((v, i) => ({
    product_id: id, label_ar: v.labelAr, label_en: v.labelEn,
    sku: v.sku || `${id!.slice(0, 8)}-${i + 1}`, price: v.price || draft.price,
    stock: v.stock, position: i,
  }))
  const { error: delErr } = await client.from('product_variants').delete().eq('product_id', id)
  if (delErr) fail('replace variants', delErr)
  const { error: insErr } = await client.from('product_variants').insert(rows)
  if (insErr) fail('save variants', insErr)
}

export async function deleteProduct(client: Client, id: string): Promise<void> {
  const { error } = await client.from('products').delete().eq('id', id)
  if (error) fail('delete product', error)
}

export async function updateMerchant(client: Client, id: string, patch: Partial<Merchant>): Promise<void> {
  const row: Row = {}
  const map: Array<[keyof Merchant, string]> = [
    ['nameAr', 'name_ar'], ['nameEn', 'name_en'], ['taglineAr', 'tagline_ar'], ['taglineEn', 'tagline_en'],
    ['aboutAr', 'about_ar'], ['aboutEn', 'about_en'], ['cityAr', 'city_ar'], ['cityEn', 'city_en'],
    ['shippingFee', 'shipping_fee'], ['freeShippingOver', 'free_shipping_over'],
    ['shippingDays', 'shipping_days'], ['returnsDays', 'returns_days'],
    ['status', 'status'], ['commissionRate', 'commission_rate'],
  ]
  map.forEach(([k, col]) => { if (patch[k] !== undefined) row[col] = patch[k] })
  if (!Object.keys(row).length) return
  const { error } = await client.from('merchants').update(row).eq('id', id)
  if (error) fail('save shop', error)
}

export async function setOrderStatus(client: Client, orderId: string, status: OrderStatus): Promise<void> {
  const { error } = await client.from('orders').update({ status }).eq('id', orderId)
  if (error) fail('move order', error)
}

export async function requestPayout(client: Client, merchantId: string): Promise<void> {
  const { error } = await client.rpc('request_payout', { p_merchant: merchantId })
  if (error) fail('request payout', error)
}

export async function markPayoutPaid(client: Client, id: string): Promise<void> {
  const { error } = await client.from('payouts').update({ status: 'paid', paid_at: new Date().toISOString() }).eq('id', id)
  if (error) fail('mark payout paid', error)
}

export async function applyVendor(
  client: Client,
  input: { nameAr: string; nameEn: string; phone: string; city: string; about: string },
): Promise<void> {
  const { data: auth } = await client.auth.getUser()
  if (!auth?.user) throw new Error('sign in to open a shop')
  const slug = `${slugify(input.nameEn || 'shop')}-${Date.now().toString(36)}`
  const { error } = await client.from('merchants').insert({
    owner_id: auth.user.id,
    slug,
    name_ar: input.nameAr,
    name_en: input.nameEn || input.nameAr,
    tagline_ar: 'دكان جديد على حانوت',
    tagline_en: 'A new shop on Hanut',
    about_ar: input.about,
    about_en: input.about,
    city_ar: input.city,
    city_en: input.city,
    letter: input.nameAr.slice(0, 1) || 'ح',
    status: 'pending',
  })
  if (error) fail('apply to open a shop', error)
}

/* ------------------------------------------------------------------ auth -- */

export async function signIn(client: Client, email: string, password: string) {
  const { error } = await client.auth.signInWithPassword({ email, password })
  if (error) throw new Error(error.message)
}

export async function signUp(client: Client, email: string, password: string, fullName: string, phone: string) {
  const { error } = await client.auth.signUp({
    email, password, options: { data: { full_name: fullName, phone } },
  })
  if (error) throw new Error(error.message)
}

export async function signOut(client: Client) {
  await client.auth.signOut()
}
