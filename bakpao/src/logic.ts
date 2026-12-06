import type {
  CashClosing, Consignment, Customer, Expense, Ingredient, IngredientMovement, Order, OrderItem, OrderPayment,
  PointEntry, Production, ProductionPlan, Product, Recipe, RecipeItem, Settings, StockClosing, StockOpname,
  Supplier, Transaction, TransactionItem, TransactionPayment, User, Variant, VariantMovement, Purchase, PurchaseItem
} from './db';
import { dayOf, groupSum, hourOf, sum } from './util';

/** Snapshot seluruh data lokal (sudah tanpa baris terhapus). */
export interface Data {
  users: User[];
  settings: Settings[];
  products: Product[];
  variants: Variant[];
  ingredients: Ingredient[];
  recipes: Recipe[];
  recipe_items: RecipeItem[];
  production_plans: ProductionPlan[];
  productions: Production[];
  ingredient_movements: IngredientMovement[];
  variant_movements: VariantMovement[];
  suppliers: Supplier[];
  purchases: Purchase[];
  purchase_items: PurchaseItem[];
  stock_opnames: StockOpname[];
  customers: Customer[];
  transactions: Transaction[];
  transaction_items: TransactionItem[];
  transaction_payments: TransactionPayment[];
  orders: Order[];
  order_items: OrderItem[];
  order_payments: OrderPayment[];
  consignments: Consignment[];
  expenses: Expense[];
  cash_closings: CashClosing[];
  stock_closings: StockClosing[];
  point_ledger: PointEntry[];
}

export const ACTIVE_ORDER: Order['status'][] = ['dipesan', 'diproduksi', 'siap'];
export const POINT_PER_RP = 1000; // 1 poin per Rp1.000
export const REDEEM_POINTS = 100; // 100 poin
export const REDEEM_VALUE = 10000; // = potongan Rp10.000

/** Turunan yang sering dipakai, dihitung sekali per snapshot. */
export function derive(d: Data) {
  const byId = <T extends { id: string }>(xs: T[]) => new Map(xs.map(x => [x.id, x]));
  const variant = byId(d.variants);
  const ingredient = byId(d.ingredients);
  const customer = byId(d.customers);
  const user = byId(d.users);
  const supplier = byId(d.suppliers);
  const physical = groupSum(d.variant_movements, m => m.variant_id, m => m.qty);
  const ingStock = groupSum(d.ingredient_movements, m => m.ingredient_id, m => m.qty);
  const points = groupSum(d.point_ledger, p => p.customer_id, p => p.points);

  const itemsByOrder = new Map<string, OrderItem[]>();
  for (const it of d.order_items) itemsByOrder.set(it.order_id, [...(itemsByOrder.get(it.order_id) || []), it]);
  const paidByOrder = groupSum(d.order_payments, p => p.order_id, p => p.amount);
  const reservedMap = new Map<string, number>();
  for (const o of d.orders) {
    if (!ACTIVE_ORDER.includes(o.status)) continue;
    for (const it of itemsByOrder.get(o.id) || []) reservedMap.set(it.variant_id, (reservedMap.get(it.variant_id) || 0) + it.qty);
  }
  const itemsByTx = new Map<string, TransactionItem[]>();
  for (const it of d.transaction_items) itemsByTx.set(it.transaction_id, [...(itemsByTx.get(it.transaction_id) || []), it]);
  const paysByTx = new Map<string, TransactionPayment[]>();
  for (const p of d.transaction_payments) paysByTx.set(p.transaction_id, [...(paysByTx.get(p.transaction_id) || []), p]);

  const recipeOf = new Map(d.recipes.map(r => [r.variant_id, r]));
  const recipeItems = new Map<string, RecipeItem[]>();
  for (const it of d.recipe_items) recipeItems.set(it.recipe_id, [...(recipeItems.get(it.recipe_id) || []), it]);
  const settings: Settings = d.settings[0] ?? {
    id: '', device_id: '', created_at: '', updated_at: '', deleted_at: null,
    store_name: 'Toko Bakpao', address: '', phone: '', overhead_per_batch: 0
  };

  const stock = (vid: string) => physical.get(vid) || 0;
  const reserved = (vid: string) => reservedMap.get(vid) || 0;
  const available = (vid: string) => stock(vid) - reserved(vid);
  const ingredientStock = (iid: string) => ingStock.get(iid) || 0;

  /** HPP = (biaya bahan per adonan + overhead per adonan) / hasil per adonan. */
  const hpp = (vid: string) => {
    const r = recipeOf.get(vid);
    if (!r || r.batch_yield <= 0) return 0;
    const bahan = sum(recipeItems.get(r.id) || [], it => it.qty_per_batch * (ingredient.get(it.ingredient_id)?.last_purchase_price || 0));
    return (bahan + settings.overhead_per_batch) / r.batch_yield;
  };

  /** Kebutuhan bahan: ceil(rencana / hasil_per_adonan) × takaran. */
  const needFor = (plan: Record<string, number>) => {
    const need = new Map<string, number>();
    for (const [vid, qty] of Object.entries(plan)) {
      const r = recipeOf.get(vid);
      if (!qty || !r) continue;
      const batches = Math.ceil(qty / r.batch_yield);
      for (const it of recipeItems.get(r.id) || []) need.set(it.ingredient_id, (need.get(it.ingredient_id) || 0) + batches * it.qty_per_batch);
    }
    return need;
  };

  const orderItems = (oid: string) => itemsByOrder.get(oid) || [];
  const orderPaid = (oid: string) => paidByOrder.get(oid) || 0;
  const txItems = (tid: string) => itemsByTx.get(tid) || [];
  const txPays = (tid: string) => paysByTx.get(tid) || [];
  const customerPoints = (cid: string) => points.get(cid) || 0;
  const priceFor = (v: Variant, c?: Customer | null) => (c?.is_wholesale ? v.wholesale_price : v.price);

  /** Ringkasan periode (tanggal lokal inklusif). */
  const summary = (from: string, to: string) => {
    const inRange = (day: string) => day >= from && day <= to;
    const tx = d.transactions.filter(t => t.status === 'selesai' && inRange(dayOf(t.transaction_at)));
    const txIds = new Set(tx.map(t => t.id));
    let omzet = 0, cogs = 0, cash = 0, qris = 0, transfer = 0, discount = 0;
    const byVariant = new Map<string, number>();
    const byVariantRp = new Map<string, number>();
    const byHour = Array<number>(24).fill(0);
    const byDay = new Map<string, number>();
    for (const t of tx) {
      omzet += t.total;
      discount += t.discount;
      byHour[hourOf(t.transaction_at)] += t.total;
      byDay.set(dayOf(t.transaction_at), (byDay.get(dayOf(t.transaction_at)) || 0) + t.total);
      for (const it of txItems(t.id)) {
        cogs += it.qty * hpp(it.variant_id);
        byVariant.set(it.variant_id, (byVariant.get(it.variant_id) || 0) + it.qty);
        byVariantRp.set(it.variant_id, (byVariantRp.get(it.variant_id) || 0) + it.qty * it.unit_price - it.discount);
      }
      for (const p of txPays(t.id)) {
        if (p.method === 'tunai') cash += p.amount;
        else if (p.method === 'qris') qris += p.amount;
        else transfer += p.amount;
      }
    }
    // Pembayaran pesanan (DP & pelunasan) dihitung pada tanggal dibayar.
    const ordersPaid = d.order_payments.filter(p => inRange(dayOf(p.paid_at)));
    let orderIn = 0;
    for (const p of ordersPaid) {
      orderIn += p.amount;
      byDay.set(dayOf(p.paid_at), (byDay.get(dayOf(p.paid_at)) || 0) + p.amount);
      if (p.method === 'tunai') cash += p.amount;
      else if (p.method === 'qris') qris += p.amount;
      else transfer += p.amount;
    }
    // HPP pesanan dihitung saat diambil (stok keluar).
    for (const m of d.variant_movements) {
      if (m.reason === 'pesanan_diambil' && inRange(dayOf(m.occurred_at))) {
        cogs += -m.qty * hpp(m.variant_id);
        byVariant.set(m.variant_id, (byVariant.get(m.variant_id) || 0) - m.qty);
      }
    }
    const ex = d.expenses.filter(e => inRange(e.expense_date));
    const expenses = sum(ex, e => e.amount);
    const cashExpenses = sum(ex.filter(e => e.method === 'tunai'), e => e.amount);
    // Pembelian bahan sudah tercatat sebagai pengeluaran kategori Bahan, dan biaya bahan
    // yang terpakai sudah masuk HPP. Laba bersih = laba kasar - pengeluaran selain Bahan.
    const opex = sum(ex.filter(e => e.category !== 'Bahan'), e => e.amount);
    const revenue = omzet + orderIn;
    return {
      tx, txIds, count: tx.length, omzet, orderIn, revenue, discount, cogs,
      gross: revenue - cogs, expenses, cashExpenses, opex, net: revenue - cogs - opex,
      cash, qris, transfer, nonCash: qris + transfer, byVariant, byVariantRp, byHour, byDay
    };
  };

  /** Kas seharusnya = kas awal + penjualan & pembayaran pesanan tunai − pengeluaran tunai. */
  const expectedCash = (day: string, opening: number) => {
    const s = summary(day, day);
    return { cashIn: s.cash, cashExpenses: s.cashExpenses, expected: opening + s.cash - s.cashExpenses };
  };

  return {
    ...d, variant, ingredient, customer, user, supplier, settings, recipeOf, recipeItems,
    stock, reserved, available, ingredientStock, hpp, needFor, orderItems, orderPaid, txItems, txPays,
    customerPoints, priceFor, summary, expectedCash,
    activeVariants: d.variants.filter(v => v.active),
    orderTotal: (o: Order) => o.total
  };
}
export type Derived = ReturnType<typeof derive>;

/** Poin yang didapat member dari total belanja. */
export const earnPoints = (total: number) => Math.floor(total / POINT_PER_RP);
