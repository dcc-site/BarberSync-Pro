import {
  alive, db, type CashClosing, type Consignment, type Customer, type Expense, type Ingredient, type IngredientMovement,
  type Order, type OrderItem, type OrderPayment, type PayMethod, type PointEntry, type Production, type ProductionPlan,
  type Product, type Purchase, type PurchaseItem, type Recipe, type RecipeItem, type Role, type Settings,
  type StockClosing, type StockOpname, type Supplier, type Transaction, type TransactionItem, type TransactionPayment,
  type User, type Variant, type VariantMovement, type VariantReason
} from './db';
import { ACTIVE_ORDER, earnPoints, REDEEM_POINTS, REDEEM_VALUE } from './logic';
import { insert, nextNo, update, write } from './repo';
import { hashPin, nowIso, sum, today, uuid } from './util';

export class UserError extends Error {}
const fail = (msg: string): never => { throw new UserError(msg); };

/* ---------- Pembacaan stok langsung dari DB (dipakai untuk validasi) ---------- */
export async function variantStock(vid: string) {
  return sum(alive(await db.variant_movements.where('variant_id').equals(vid).toArray()), m => m.qty);
}
export async function variantReserved(vid: string, exceptOrder?: string) {
  const orders = alive(await db.orders.toArray()).filter(o => ACTIVE_ORDER.includes(o.status) && o.id !== exceptOrder);
  let r = 0;
  for (const o of orders) r += sum(alive(await db.order_items.where('order_id').equals(o.id).toArray()).filter(i => i.variant_id === vid), i => i.qty);
  return r;
}
export async function variantAvailable(vid: string) {
  return (await variantStock(vid)) - (await variantReserved(vid));
}
export async function ingredientStock(iid: string) {
  return sum(alive(await db.ingredient_movements.where('ingredient_id').equals(iid).toArray()), m => m.qty);
}
async function points(cid: string) {
  return sum(alive(await db.point_ledger.where('customer_id').equals(cid).toArray()), p => p.points);
}

const vMove = (variant_id: string, qty: number, reason: VariantReason, ref_id: string | null, occurred_at = nowIso()) =>
  insert<VariantMovement>('variant_movements', { variant_id, qty, reason, ref_id, occurred_at });
const iMove = (ingredient_id: string, qty: number, reason: IngredientMovement['reason'], ref_id: string | null, occurred_at = nowIso()) =>
  insert<IngredientMovement>('ingredient_movements', { ingredient_id, qty, reason, ref_id, occurred_at });

/* ---------- A. Kasir ---------- */
export interface CartLine { variant_id: string; qty: number; discount?: number }
export interface Checkout {
  lines: CartLine[];
  customer_id: string | null;
  discount: number; // diskon transaksi (Rp), termasuk tukar poin
  redeem: boolean; // tukar 100 poin
  method: PayMethod;
  cash_received: number | null;
  cashier_id: string;
}

export function priceLines(lines: CartLine[], variants: Map<string, Variant>, customer?: Customer | null) {
  return lines.filter(l => l.qty > 0).map(l => {
    const v = variants.get(l.variant_id) ?? fail('Varian tidak ditemukan');
    const unit = customer?.is_wholesale ? v.wholesale_price : v.price;
    const disc = Math.min(Math.max(0, l.discount || 0), unit * l.qty);
    return { ...l, unit_price: unit, discount: disc, line_total: unit * l.qty - disc };
  });
}

export async function checkout(c: Checkout) {
  return write(async () => {
    const variants = new Map(alive(await db.variants.toArray()).map(v => [v.id, v]));
    const customer = c.customer_id ? await db.customers.get(c.customer_id) : null;
    const lines = priceLines(c.lines, variants, customer);
    if (!lines.length) fail('Keranjang kosong');
    for (const l of lines) {
      const avail = await variantAvailable(l.variant_id);
      if (l.qty > avail) fail(`Stok ${variants.get(l.variant_id)!.name} tidak cukup (tersedia ${avail})`);
    }
    const subtotal = sum(lines, l => l.line_total);
    let discount = Math.max(0, c.discount || 0);
    if (c.redeem) {
      if (!customer?.is_member) fail('Tukar poin hanya untuk member');
      if ((await points(customer!.id)) < REDEEM_POINTS) fail('Poin belum cukup');
      discount += REDEEM_VALUE;
    }
    discount = Math.min(discount, subtotal);
    const total = subtotal - discount;
    if (c.method === 'tunai' && (c.cash_received ?? total) < total) fail('Uang diterima kurang');
    const at = nowIso();
    const tx = await insert<Transaction>('transactions', {
      transaction_no: await nextNo('tx'), customer_id: customer?.id ?? null, cashier_id: c.cashier_id,
      subtotal, discount, total, status: 'selesai', cancelled_by: null, cancel_reason: null, transaction_at: at
    });
    for (const l of lines) {
      await insert<TransactionItem>('transaction_items', { transaction_id: tx.id, variant_id: l.variant_id, qty: l.qty, unit_price: l.unit_price, discount: l.discount, note: null });
      await vMove(l.variant_id, -l.qty, 'jual', tx.id, at);
    }
    await insert<TransactionPayment>('transaction_payments', {
      transaction_id: tx.id, method: c.method, amount: total,
      cash_received: c.method === 'tunai' ? (c.cash_received ?? total) : null
    });
    if (customer?.is_member) {
      if (c.redeem) await insert<PointEntry>('point_ledger', { customer_id: customer.id, points: -REDEEM_POINTS, reason: 'tukar', ref_id: tx.id });
      const p = earnPoints(total);
      if (p) await insert<PointEntry>('point_ledger', { customer_id: customer.id, points: p, reason: 'belanja', ref_id: tx.id });
      await update<Customer>('customers', customer.id, { points: await points(customer.id) });
    }
    return tx;
  });
}

/** Pembatalan (pemilik saja): baris pergerakan balik, transaksi ditandai dibatalkan. */
export async function voidTransaction(id: string, by: User, reason: string) {
  if (by.role !== 'pemilik') fail('Hanya pemilik yang bisa membatalkan transaksi');
  return write(async () => {
    const t = (await db.transactions.get(id)) ?? fail('Transaksi tidak ditemukan');
    if (t.status === 'dibatalkan') fail('Transaksi sudah dibatalkan');
    const moves = alive(await db.variant_movements.toArray()).filter(m => m.ref_id === id && m.reason === 'jual');
    for (const m of moves) await vMove(m.variant_id, -m.qty, 'batal_jual', id);
    if (t.customer_id) {
      const pts = alive(await db.point_ledger.where('customer_id').equals(t.customer_id).toArray()).filter(p => p.ref_id === id);
      for (const p of pts) await insert<PointEntry>('point_ledger', { customer_id: p.customer_id, points: -p.points, reason: 'batal', ref_id: id });
      if (pts.length) await update<Customer>('customers', t.customer_id, { points: await points(t.customer_id) });
    }
    await update<Transaction>('transactions', id, { status: 'dibatalkan', cancelled_by: by.id, cancel_reason: reason || null });
  });
}

/* ---------- B. Pesanan ---------- */
export interface NewOrder {
  customer_id: string;
  pickup_at: string;
  items: { variant_id: string; qty: number }[];
  dp: number;
  dp_method: PayMethod;
  created_by: string;
}
export async function createOrder(o: NewOrder) {
  return write(async () => {
    const cust = (await db.customers.get(o.customer_id)) ?? fail('Pilih pelanggan');
    const items = o.items.filter(i => i.qty > 0);
    if (!items.length) fail('Isi minimal satu varian');
    const priced = [];
    for (const i of items) {
      const v = (await db.variants.get(i.variant_id)) ?? fail('Varian tidak ditemukan');
      priced.push({ ...i, unit_price: cust.is_wholesale ? v.wholesale_price : v.price });
    }
    const total = sum(priced, i => i.qty * i.unit_price);
    if (o.dp > total) fail('DP melebihi total pesanan');
    const order = await insert<Order>('orders', { order_no: await nextNo('po'), customer_id: cust.id, pickup_at: o.pickup_at, status: 'dipesan', total, created_by: o.created_by });
    for (const i of priced) await insert<OrderItem>('order_items', { order_id: order.id, variant_id: i.variant_id, qty: i.qty, unit_price: i.unit_price });
    if (o.dp > 0) await insert<OrderPayment>('order_payments', { order_id: order.id, method: o.dp_method, amount: o.dp, paid_at: nowIso() });
    return order;
  });
}

export async function orderPaidAmount(oid: string) {
  return sum(alive(await db.order_payments.where('order_id').equals(oid).toArray()), p => p.amount);
}

export async function payOrder(oid: string, amount: number, method: PayMethod) {
  return write(async () => {
    const o = (await db.orders.get(oid)) ?? fail('Pesanan tidak ditemukan');
    if (o.status === 'batal' || o.status === 'diambil') fail('Pesanan sudah ditutup');
    const sisa = o.total - (await orderPaidAmount(oid));
    if (amount <= 0) fail('Isi jumlah pembayaran');
    if (amount > sisa) fail(`Melebihi sisa tagihan`);
    await insert<OrderPayment>('order_payments', { order_id: oid, method, amount, paid_at: nowIso() });
  });
}

export const NEXT_STATUS: Partial<Record<Order['status'], Order['status']>> = { dipesan: 'diproduksi', diproduksi: 'siap', siap: 'diambil' };

/** Stok berkurang saat pesanan diambil; pesanan harus lunas. */
export async function setOrderStatus(oid: string, status: Order['status']) {
  return write(async () => {
    const o = (await db.orders.get(oid)) ?? fail('Pesanan tidak ditemukan');
    if (o.status === 'diambil' || o.status === 'batal') fail('Pesanan sudah ditutup');
    if (status === 'diambil') {
      if ((await orderPaidAmount(oid)) < o.total) fail('Pesanan harus lunas sebelum diambil');
      const items = alive(await db.order_items.where('order_id').equals(oid).toArray());
      for (const i of items) {
        const phys = await variantStock(i.variant_id);
        if (phys < i.qty) {
          const v = await db.variants.get(i.variant_id);
          fail(`Stok fisik ${v?.name} kurang (${phys}). Catat produksi dulu.`);
        }
      }
      for (const i of items) await vMove(i.variant_id, -i.qty, 'pesanan_diambil', oid);
      const cust = await db.customers.get(o.customer_id);
      if (cust?.is_member) {
        const p = earnPoints(o.total);
        if (p) {
          await insert<PointEntry>('point_ledger', { customer_id: cust.id, points: p, reason: 'pesanan', ref_id: oid });
          await update<Customer>('customers', cust.id, { points: await points(cust.id) });
        }
      }
    }
    await update<Order>('orders', oid, { status });
  });
}

/* ---------- C. Produksi ---------- */
export async function savePlan(plan_date: string, variant_id: string, planned_qty: number, by: string) {
  return write(async () => {
    const existing = alive(await db.production_plans.where('plan_date').equals(plan_date).toArray()).find(p => p.variant_id === variant_id);
    if (existing) await update<ProductionPlan>('production_plans', existing.id, { planned_qty });
    else await insert<ProductionPlan>('production_plans', { plan_date, variant_id, planned_qty, created_by: by });
  });
}

export interface ProductionInput { variant_id: string; planned_qty: number; produced_qty: number; failed_qty: number }
/** Bahan berkurang ceil(rencana / hasil_per_adonan) × takaran; bakpao bertambah sejumlah hasil jadi. */
export async function recordProduction(rows: ProductionInput[], by: string, date = today()) {
  return write(async () => {
    const out: Production[] = [];
    for (const r of rows.filter(r => r.planned_qty > 0)) {
      const rec = alive(await db.recipes.where('variant_id').equals(r.variant_id).toArray())[0] ?? fail('Resep belum diisi untuk varian ini');
      const batches = Math.ceil(r.planned_qty / rec.batch_yield);
      const p = await insert<Production>('productions', { production_date: date, variant_id: r.variant_id, batches, produced_qty: r.produced_qty, failed_qty: r.failed_qty, created_by: by });
      for (const it of alive(await db.recipe_items.where('recipe_id').equals(rec.id).toArray())) await iMove(it.ingredient_id, -batches * it.qty_per_batch, 'produksi', p.id);
      if (r.produced_qty > 0) await vMove(r.variant_id, r.produced_qty, 'produksi', p.id);
      const plan = alive(await db.production_plans.where('plan_date').equals(date).toArray()).find(x => x.variant_id === r.variant_id);
      if (plan) await update<ProductionPlan>('production_plans', plan.id, { planned_qty: 0 });
      out.push(p);
    }
    if (!out.length) fail('Isi rencana produksi dulu');
    return out;
  });
}

export async function saveRecipe(variant_id: string, batch_yield: number, items: { ingredient_id: string; qty_per_batch: number }[]) {
  if (batch_yield <= 0) fail('Hasil per adonan harus lebih dari 0');
  return write(async () => {
    let rec = alive(await db.recipes.where('variant_id').equals(variant_id).toArray())[0];
    if (rec) await update<Recipe>('recipes', rec.id, { batch_yield });
    else rec = await insert<Recipe>('recipes', { variant_id, batch_yield });
    const cur = alive(await db.recipe_items.where('recipe_id').equals(rec.id).toArray());
    for (const c of cur) if (!items.some(i => i.ingredient_id === c.ingredient_id && i.qty_per_batch > 0)) await update<RecipeItem>('recipe_items', c.id, { deleted_at: nowIso() });
    for (const i of items.filter(i => i.qty_per_batch > 0)) {
      const ex = cur.find(c => c.ingredient_id === i.ingredient_id);
      if (ex) { if (ex.qty_per_batch !== i.qty_per_batch) await update<RecipeItem>('recipe_items', ex.id, { qty_per_batch: i.qty_per_batch }); }
      else await insert<RecipeItem>('recipe_items', { recipe_id: rec.id, ingredient_id: i.ingredient_id, qty_per_batch: i.qty_per_batch });
    }
  });
}

/* ---------- D. Bahan baku ---------- */
export async function saveIngredient(i: Partial<Ingredient> & { name: string; unit: string; min_stock: number }) {
  if (!i.name.trim()) fail('Isi nama bahan');
  return write(async () => {
    if (i.id) await update<Ingredient>('ingredients', i.id, { name: i.name, unit: i.unit, min_stock: i.min_stock, supplier_id: i.supplier_id ?? null, last_purchase_price: i.last_purchase_price ?? 0 });
    else await insert<Ingredient>('ingredients', { name: i.name, unit: i.unit, min_stock: i.min_stock, last_purchase_price: i.last_purchase_price ?? 0, supplier_id: i.supplier_id ?? null });
  });
}

export async function findOrCreateSupplier(name: string, phone = '') {
  const n = name.trim();
  if (!n) return null;
  const ex = alive(await db.suppliers.toArray()).find(s => s.name.toLowerCase() === n.toLowerCase());
  if (ex) return ex;
  return insert<Supplier>('suppliers', { name: n, phone });
}

export interface PurchaseInput { ingredient_id: string; qty: number; unit_price: number }
/** Pembelian: stok masuk, harga beli terakhir, juga dicatat sebagai pengeluaran kategori Bahan. */
export async function recordPurchase(items: PurchaseInput[], supplierName: string, method: PayMethod, by: string, date = today()) {
  const valid = items.filter(i => i.qty > 0);
  if (!valid.length) fail('Isi jumlah pembelian');
  return write(async () => {
    const sup = await findOrCreateSupplier(supplierName);
    const total = sum(valid, i => i.qty * i.unit_price);
    const p = await insert<Purchase>('purchases', { purchase_date: date, supplier_id: sup?.id ?? null, total, created_by: by });
    const names: string[] = [];
    for (const i of valid) {
      const ing = (await db.ingredients.get(i.ingredient_id)) ?? fail('Bahan tidak ditemukan');
      await insert<PurchaseItem>('purchase_items', { purchase_id: p.id, ingredient_id: i.ingredient_id, qty: i.qty, unit_price: i.unit_price });
      await iMove(i.ingredient_id, i.qty, 'pembelian', p.id);
      await update<Ingredient>('ingredients', ing.id, { last_purchase_price: i.unit_price || ing.last_purchase_price, supplier_id: sup?.id ?? ing.supplier_id });
      names.push(ing.name);
    }
    await insert<Expense>('expenses', { expense_date: date, category: 'Bahan', amount: total, method, note: 'Beli ' + names.join(', ') + (sup ? ' · ' + sup.name : ''), created_by: by });
    return p;
  });
}

/** Stok opname: selisih tercatat, stok disesuaikan lewat pergerakan 'opname'. */
export async function recordOpname(counts: { ingredient_id: string; physical_qty: number }[], by: string, date = today()) {
  return write(async () => {
    let n = 0;
    for (const c of counts) {
      const sys = await ingredientStock(c.ingredient_id);
      const diff = Math.round((c.physical_qty - sys) * 1e6) / 1e6;
      if (Math.abs(diff) < 1e-9) continue;
      const op = await insert<StockOpname>('stock_opnames', { opname_date: date, ingredient_id: c.ingredient_id, system_qty: sys, physical_qty: c.physical_qty, difference: diff, created_by: by });
      await iMove(c.ingredient_id, diff, 'opname', op.id);
      n++;
    }
    return n;
  });
}

/* ---------- E. Bakpao jadi ---------- */
/** Tutup stok harian: catat sisa, buang sebagian; sisanya dijual ulang. */
export async function closeStock(rows: { variant_id: string; discarded_qty: number }[], date = today()) {
  return write(async () => {
    let buang = 0;
    for (const r of rows) {
      const remain = await variantStock(r.variant_id);
      const d = Math.min(Math.max(0, r.discarded_qty), Math.max(0, remain));
      const sc = await insert<StockClosing>('stock_closings', { closing_date: date, variant_id: r.variant_id, remaining_qty: remain - d, discarded_qty: d });
      if (d > 0) await vMove(r.variant_id, -d, 'buang', sc.id);
      buang += d;
    }
    return buang;
  });
}

export async function createConsignment(outlet_name: string, variant_id: string, qty: number) {
  if (!outlet_name.trim() || qty <= 0) fail('Isi nama warung dan jumlah');
  return write(async () => {
    const avail = await variantAvailable(variant_id);
    if (qty > avail) fail(`Stok tidak cukup (tersedia ${avail})`);
    const c = await insert<Consignment>('consignments', { outlet_name: outlet_name.trim(), variant_id, qty, sold_qty: 0, returned_qty: 0, sent_at: nowIso(), settled_at: null });
    await vMove(variant_id, -qty, 'titip_keluar', c.id);
    return c;
  });
}

/** Titipan selesai: laku dihitung dengan harga grosir (dicatat sebagai transaksi), sisa kembali ke stok. */
export async function settleConsignment(id: string, sold: number, method: PayMethod, by: string) {
  return write(async () => {
    const c = (await db.consignments.get(id)) ?? fail('Titipan tidak ditemukan');
    if (c.settled_at) fail('Titipan sudah diselesaikan');
    const s = Math.min(Math.max(0, sold), c.qty);
    const ret = c.qty - s;
    const at = nowIso();
    await update<Consignment>('consignments', id, { sold_qty: s, returned_qty: ret, settled_at: at });
    if (ret > 0) await vMove(c.variant_id, ret, 'titip_kembali', id, at);
    if (s > 0) {
      const v = (await db.variants.get(c.variant_id)) ?? fail('Varian tidak ditemukan');
      const total = s * v.wholesale_price;
      const tx = await insert<Transaction>('transactions', {
        transaction_no: await nextNo('tx'), customer_id: null, cashier_id: by, subtotal: total, discount: 0, total,
        status: 'selesai', cancelled_by: null, cancel_reason: null, transaction_at: at
      });
      // Stok sudah keluar saat dititip, jadi tidak ada pergerakan 'jual' di sini.
      await insert<TransactionItem>('transaction_items', { transaction_id: tx.id, variant_id: c.variant_id, qty: s, unit_price: v.wholesale_price, discount: 0, note: 'Titipan ' + c.outlet_name });
      await insert<TransactionPayment>('transaction_payments', { transaction_id: tx.id, method, amount: total, cash_received: method === 'tunai' ? total : null });
    }
    return { sold: s, returned: ret };
  });
}

/* ---------- F. Pelanggan ---------- */
export async function saveCustomer(c: { id?: string; name: string; phone: string; is_wholesale: boolean; is_member: boolean }) {
  if (!c.name.trim()) fail('Isi nama');
  return write(async () => {
    if (c.id) await update<Customer>('customers', c.id, { name: c.name.trim(), phone: c.phone.trim(), is_wholesale: c.is_wholesale, is_member: c.is_member });
    else return insert<Customer>('customers', { name: c.name.trim(), phone: c.phone.trim(), is_wholesale: c.is_wholesale, is_member: c.is_member, points: 0 });
  });
}

/* ---------- G. Keuangan ---------- */
export async function addExpense(e: { category: string; amount: number; method: PayMethod; note: string; created_by: string; date?: string }) {
  if (e.amount <= 0) fail('Isi jumlah');
  return write(() => insert<Expense>('expenses', { expense_date: e.date ?? today(), category: e.category, amount: e.amount, method: e.method, note: e.note || '-', created_by: e.created_by }));
}

/** Satu tutup kas per tanggal: id diturunkan dari tanggal agar perangkat lain menimpa baris yang sama. */
export const closingId = (date: string) => 'cc000000-0000-4000-8000-0000' + date.replace(/-/g, '');

export async function saveCashClosing(c: Omit<CashClosing, 'id' | 'device_id' | 'created_at' | 'updated_at' | 'deleted_at'>) {
  return write(async () => {
    const id = closingId(c.closing_date);
    if (await db.cash_closings.get(id)) await update<CashClosing>('cash_closings', id, c);
    else await insert<CashClosing>('cash_closings', { id, ...c });
  });
}

/* ---------- I. Pengaturan ---------- */
export const SETTINGS_ID = '00000000-0000-4000-8000-000000000001';
export async function saveSettings(s: Partial<Settings>) {
  return write(async () => {
    if (await db.settings.get(SETTINGS_ID)) await update<Settings>('settings', SETTINGS_ID, s);
    else await insert<Settings>('settings', { id: SETTINGS_ID, store_name: '', address: '', phone: '', overhead_per_batch: 0, ...s } as Settings);
  });
}

export async function saveVariant(v: { id?: string; name: string; price: number; wholesale_price: number; color: string; active: boolean }) {
  if (!v.name.trim()) fail('Isi nama varian');
  if (v.price <= 0) fail('Isi harga ecer');
  return write(async () => {
    if (v.id) return update<Variant>('variants', v.id, { name: v.name.trim(), price: v.price, wholesale_price: v.wholesale_price || v.price, color: v.color, active: v.active });
    let product = alive(await db.products.toArray())[0];
    if (!product) product = await insert<Product>('products', { name: 'Bakpao', active: true });
    await insert<Variant>('variants', { product_id: product.id, name: v.name.trim(), price: v.price, wholesale_price: v.wholesale_price || v.price, color: v.color, active: v.active });
  });
}

export async function setPin(userId: string, pin: string) {
  if (!/^\d{4}$/.test(pin)) fail('PIN harus 4 angka');
  const pin_hash = await hashPin(userId, pin);
  return write(() => update<User>('users', userId, { pin_hash }));
}

export async function saveUser(u: { id?: string; name: string; role: Role; pin?: string; active: boolean }) {
  if (!u.name.trim()) fail('Isi nama');
  if (!u.id && !/^\d{4}$/.test(u.pin || '')) fail('PIN harus 4 angka');
  const id = u.id ?? uuid();
  const pin_hash = u.pin ? await hashPin(id, u.pin) : null;
  return write(async () => {
    if (u.id) {
      if (!u.active || u.role !== 'pemilik') {
        const owners = alive(await db.users.toArray()).filter(x => x.role === 'pemilik' && x.active && x.id !== u.id);
        const me = await db.users.get(u.id);
        if (me?.role === 'pemilik' && !owners.length) fail('Harus ada minimal satu pemilik aktif');
      }
      await update<User>('users', u.id, { name: u.name.trim(), role: u.role, active: u.active, ...(pin_hash ? { pin_hash } : {}) });
    } else {
      await insert<User>('users', { id, name: u.name.trim(), role: u.role, pin_hash: pin_hash!, active: true });
    }
  });
}
