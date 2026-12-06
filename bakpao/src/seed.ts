import type {
  Customer, Ingredient, Order, OrderItem, OrderPayment, Product, Recipe, RecipeItem, Settings, Supplier, Transaction,
  TransactionItem, TransactionPayment, User, Variant, VariantMovement, IngredientMovement, Expense
} from './db';
import { SETTINGS_ID } from './actions';
import { insert, nextNo, write } from './repo';
import { addDays, hashPin, localIso, today, uuid } from './util';

export interface SetupInput {
  store_name: string;
  owner_name: string;
  owner_pin: string;
  seller_name?: string;
  seller_pin?: string;
  demo: boolean;
}

/** Penyiapan pertama di perangkat ini (tanpa server). */
export async function setupStore(s: SetupInput) {
  // Hash PIN dihitung di luar transaksi IndexedDB (crypto.subtle bukan operasi Dexie).
  const ownerId = uuid();
  const ownerHash = await hashPin(ownerId, s.owner_pin);
  const sellerId = s.seller_name && s.seller_pin ? uuid() : '';
  const sellerHash = sellerId ? await hashPin(sellerId, s.seller_pin!) : '';
  return write(async () => {
    await insert<Settings>('settings', { id: SETTINGS_ID, store_name: s.store_name || 'Toko Bakpao', address: '', phone: '', overhead_per_batch: s.demo ? 9000 : 0 });
    await insert<User>('users', { id: ownerId, name: s.owner_name || 'Pemilik', role: 'pemilik', pin_hash: ownerHash, active: true });
    if (sellerId) await insert<User>('users', { id: sellerId, name: s.seller_name!, role: 'penjual', pin_hash: sellerHash, active: true });
    const product = await insert<Product>('products', { name: 'Bakpao', active: true });
    if (s.demo) await demo(product.id, ownerId, sellerId || ownerId);
  });
}

/** Data contoh sesuai prototipe. */
async function demo(productId: string, ownerId: string, sellerId: string) {
  const T = today();
  const sup = {
    makmur: await insert<Supplier>('suppliers', { name: 'Toko Makmur', phone: '' }),
    pasar: await insert<Supplier>('suppliers', { name: 'Pasar Baru', phone: '' })
  };
  const V: Record<string, Variant> = {};
  const vs: [string, string, number, number, string, number][] = [
    ['ay', 'Ayam', 7000, 6000, '#e2a65c', 96], ['co', 'Cokelat', 6000, 5000, '#6b3e26', 58],
    ['kh', 'Kacang hijau', 5000, 4200, '#7a9a3a', 31], ['ke', 'Keju', 7000, 6000, '#f2c230', 13],
    ['km', 'Kacang merah', 5000, 4200, '#9b2c2c', 0], ['po', 'Polos', 3500, 3000, '#d9cbb5', 34]
  ];
  for (const [k, name, price, wholesale_price, color] of vs) V[k] = await insert<Variant>('variants', { product_id: productId, name, price, wholesale_price, color, active: true });
  const I: Record<string, Ingredient> = {};
  const ings: [string, string, string, number, number, number, Supplier][] = [
    ['tp', 'Tepung terigu', 'kg', 18, 10, 12000, sup.makmur], ['gl', 'Gula pasir', 'kg', 4, 3, 16000, sup.makmur],
    ['rg', 'Ragi instan', 'gram', 180, 200, 90, sup.makmur], ['mt', 'Mentega putih', 'kg', 3, 2, 28000, sup.makmur],
    ['ay', 'Daging ayam', 'kg', 5, 4, 42000, sup.pasar], ['cs', 'Selai cokelat', 'kg', 2.5, 2, 45000, sup.makmur],
    ['kh', 'Kacang hijau kupas', 'kg', 3, 2, 24000, sup.pasar], ['kj', 'Keju cheddar', 'kg', 0.8, 1, 95000, sup.makmur],
    ['km', 'Kacang merah', 'kg', 1, 2, 26000, sup.pasar]
  ];
  for (const [k, name, unit, st, min_stock, price, s] of ings) {
    I[k] = await insert<Ingredient>('ingredients', { name, unit, min_stock, last_purchase_price: price, supplier_id: s.id });
    await insert<IngredientMovement>('ingredient_movements', { ingredient_id: I[k].id, qty: st, reason: 'koreksi', ref_id: null, occurred_at: localIso(addDays(T, -14), '06:00') });
  }
  const base: [string, number][] = [['tp', 1], ['gl', 0.15], ['rg', 22], ['mt', 0.08]];
  const fill: Record<string, [string, number] | null> = { ay: ['ay', 1.1], co: ['cs', 0.6], kh: ['kh', 0.7], ke: ['kj', 0.5], km: ['km', 0.7], po: null };
  for (const [k] of vs) {
    const r = await insert<Recipe>('recipes', { variant_id: V[k].id, batch_yield: 30 });
    const items = [...base, ...(fill[k] ? [fill[k]!] : [])];
    for (const [ik, q] of items) await insert<RecipeItem>('recipe_items', { recipe_id: r.id, ingredient_id: I[ik].id, qty_per_batch: q });
  }
  const C: Customer[] = [];
  for (const [name, phone, w, m] of [['Bu Sari', '081211110001', false, true], ['Warung Pak Joko', '081211110002', true, false], ['Katering Dewi', '081211110003', true, true], ['Mas Andi', '081211110004', false, true]] as const)
    C.push(await insert<Customer>('customers', { name, phone, is_wholesale: w, is_member: m, points: 0 }));

  // Riwayat 7 hari: stok awal cukup besar lalu transaksi contoh.
  let seed = 7;
  const rnd = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
  const hw = [0, 0, 0, 0, 0, 0, 1, 4, 5, 3, 2, 2, 3, 2, 2, 3, 5, 6, 4, 2, 1, 0, 0, 0];
  const nowH = new Date().getHours();
  const sold: Record<string, number> = {};
  const txs: { day: string; h: number; items: Record<string, number> }[] = [];
  for (let d = -6; d <= 0; d++) {
    const day = addDays(T, d);
    for (let h = 6; h < 21; h++) {
      if (d === 0 && h > nowH) break;
      const n = Math.round(hw[h] * (0.6 + rnd() * 0.8));
      for (let k = 0; k < n; k++) {
        const items: Record<string, number> = {};
        const m = 1 + Math.floor(rnd() * 3);
        for (let j = 0; j < m; j++) {
          const r = rnd();
          const vid = r < 0.32 ? 'ay' : r < 0.55 ? 'co' : r < 0.7 ? 'kh' : r < 0.82 ? 'ke' : r < 0.9 ? 'km' : 'po';
          items[vid] = (items[vid] || 0) + 1 + Math.floor(rnd() * 3);
        }
        txs.push({ day, h, items });
        for (const [v, q] of Object.entries(items)) sold[v] = (sold[v] || 0) + q;
      }
    }
  }
  for (const [k, , , , , st] of vs) {
    const q = st + (sold[k] || 0) + 40;
    await insert<VariantMovement>('variant_movements', { variant_id: V[k].id, qty: q, reason: 'koreksi', ref_id: null, occurred_at: localIso(addDays(T, -7), '05:00') });
  }
  for (const t of txs) {
    const at = localIso(t.day, `${t.h}:${String(Math.floor(rnd() * 59)).padStart(2, '0')}`);
    const lines = Object.entries(t.items).map(([k, q]) => ({ v: V[k], q }));
    const total = lines.reduce((a, l) => a + l.q * l.v.price, 0);
    const r2 = rnd();
    const method = r2 < 0.62 ? 'tunai' : r2 < 0.9 ? 'qris' : 'transfer';
    const tx = await insert<Transaction>('transactions', { transaction_no: await nextNo('tx'), customer_id: null, cashier_id: sellerId, subtotal: total, discount: 0, total, status: 'selesai', cancelled_by: null, cancel_reason: null, transaction_at: at, created_at: at });
    for (const l of lines) {
      await insert<TransactionItem>('transaction_items', { transaction_id: tx.id, variant_id: l.v.id, qty: l.q, unit_price: l.v.price, discount: 0, note: null });
      await insert<VariantMovement>('variant_movements', { variant_id: l.v.id, qty: -l.q, reason: 'jual', ref_id: tx.id, occurred_at: at });
    }
    await insert<TransactionPayment>('transaction_payments', { transaction_id: tx.id, method, amount: total, cash_received: method === 'tunai' ? total : null });
  }
  // Sisihkan 40 per varian sebagai sisa yang dibuang agar stok akhir sesuai contoh.
  for (const [k] of vs) await insert<VariantMovement>('variant_movements', { variant_id: V[k].id, qty: -40, reason: 'buang', ref_id: null, occurred_at: localIso(addDays(T, -1), '21:00') });
  for (let d = -6; d <= 0; d++) {
    const day = addDays(T, d);
    if (d % 3 === 0) await insert<Expense>('expenses', { expense_date: day, category: 'Gas', amount: 25000, method: 'tunai', note: 'Isi ulang elpiji', created_by: ownerId });
  }
  const order = async (cust: Customer, day: string, time: string, items: [string, number][], dp: [number, 'tunai' | 'transfer'] | null, status: Order['status']) => {
    const priced = items.map(([k, q]) => ({ v: V[k], q, p: cust.is_wholesale ? V[k].wholesale_price : V[k].price }));
    const total = priced.reduce((a, x) => a + x.q * x.p, 0);
    const o = await insert<Order>('orders', { order_no: await nextNo('po'), customer_id: cust.id, pickup_at: localIso(day, time), status, total, created_by: ownerId });
    for (const x of priced) await insert<OrderItem>('order_items', { order_id: o.id, variant_id: x.v.id, qty: x.q, unit_price: x.p });
    if (dp) await insert<OrderPayment>('order_payments', { order_id: o.id, method: dp[1], amount: dp[0], paid_at: localIso(addDays(T, -1), '10:00') });
  };
  await order(C[2], T, '15:00', [['ay', 40], ['co', 30]], [200000, 'transfer'], 'diproduksi');
  await order(C[0], T, '17:30', [['ke', 5], ['kh', 5]], null, 'siap');
  await order(C[1], addDays(T, 1), '06:30', [['ay', 20], ['po', 20]], [100000, 'tunai'], 'dipesan');
}
