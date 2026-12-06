import Dexie, { type Table } from 'dexie';

/** Kolom yang dimiliki setiap tabel (sama dengan skema Supabase). */
export interface Base {
  id: string;
  device_id: string;
  created_at: string;
  updated_at: string;
  deleted_at: string | null;
}

export type Role = 'pemilik' | 'penjual';
export type PayMethod = 'tunai' | 'qris' | 'transfer';
export type OrderStatus = 'dipesan' | 'diproduksi' | 'siap' | 'diambil' | 'batal';

export interface User extends Base { name: string; role: Role; pin_hash: string; active: boolean }
export interface Settings extends Base { store_name: string; address: string; phone: string; overhead_per_batch: number }
export interface Product extends Base { name: string; active: boolean }
export interface Variant extends Base { product_id: string; name: string; price: number; wholesale_price: number; color: string; active: boolean }
export interface Ingredient extends Base { name: string; unit: string; min_stock: number; last_purchase_price: number; supplier_id: string | null }
export interface Recipe extends Base { variant_id: string; batch_yield: number }
export interface RecipeItem extends Base { recipe_id: string; ingredient_id: string; qty_per_batch: number }
export interface ProductionPlan extends Base { plan_date: string; variant_id: string; planned_qty: number; created_by: string }
export interface Production extends Base { production_date: string; variant_id: string; batches: number; produced_qty: number; failed_qty: number; created_by: string }
export interface IngredientMovement extends Base { ingredient_id: string; qty: number; reason: 'pembelian' | 'produksi' | 'opname' | 'koreksi'; ref_id: string | null; occurred_at: string }
export type VariantReason = 'produksi' | 'jual' | 'pesanan_diambil' | 'titip_keluar' | 'titip_kembali' | 'buang' | 'batal_jual' | 'koreksi';
export interface VariantMovement extends Base { variant_id: string; qty: number; reason: VariantReason; ref_id: string | null; occurred_at: string }
export interface Supplier extends Base { name: string; phone: string }
export interface Purchase extends Base { purchase_date: string; supplier_id: string | null; total: number; created_by: string }
export interface PurchaseItem extends Base { purchase_id: string; ingredient_id: string; qty: number; unit_price: number }
export interface StockOpname extends Base { opname_date: string; ingredient_id: string; system_qty: number; physical_qty: number; difference: number; created_by: string }
export interface Customer extends Base { name: string; phone: string; is_wholesale: boolean; is_member: boolean; points: number }
export interface Transaction extends Base { transaction_no: string; customer_id: string | null; cashier_id: string; subtotal: number; discount: number; total: number; status: 'selesai' | 'dibatalkan'; cancelled_by: string | null; cancel_reason: string | null; transaction_at: string }
export interface TransactionItem extends Base { transaction_id: string; variant_id: string; qty: number; unit_price: number; discount: number; note: string | null }
export interface TransactionPayment extends Base { transaction_id: string; method: PayMethod; amount: number; cash_received: number | null }
export interface Order extends Base { order_no: string; customer_id: string; pickup_at: string; status: OrderStatus; total: number; created_by: string }
export interface OrderItem extends Base { order_id: string; variant_id: string; qty: number; unit_price: number }
export interface OrderPayment extends Base { order_id: string; method: PayMethod; amount: number; paid_at: string }
export interface Consignment extends Base { outlet_name: string; variant_id: string; qty: number; sold_qty: number; returned_qty: number; sent_at: string; settled_at: string | null }
export interface Expense extends Base { expense_date: string; category: string; amount: number; method: PayMethod; note: string; created_by: string }
export interface CashClosing extends Base { closing_date: string; opening_cash: number; cash_in: number; cash_expenses: number; expected_cash: number; actual_cash: number; difference: number; closed_by: string }
export interface StockClosing extends Base { closing_date: string; variant_id: string; remaining_qty: number; discarded_qty: number }
export interface PointEntry extends Base { customer_id: string; points: number; reason: string; ref_id: string | null }

export interface OutboxEntry { seq?: number; table: TableName; row_id: string; queued_at: string }
export interface Meta { key: string; value: unknown }

/** Tabel yang disinkronkan, beserta indeks lokal tambahan. */
export const TABLES = {
  users: '',
  settings: '',
  products: '',
  variants: 'product_id',
  ingredients: '',
  recipes: 'variant_id',
  recipe_items: 'recipe_id',
  production_plans: 'plan_date',
  productions: 'production_date',
  ingredient_movements: 'ingredient_id, occurred_at',
  variant_movements: 'variant_id, occurred_at',
  suppliers: '',
  purchases: 'purchase_date',
  purchase_items: 'purchase_id',
  stock_opnames: 'opname_date',
  customers: '',
  transactions: 'transaction_at, customer_id',
  transaction_items: 'transaction_id',
  transaction_payments: 'transaction_id',
  orders: 'pickup_at, status',
  order_items: 'order_id',
  order_payments: 'order_id, paid_at',
  consignments: 'sent_at',
  expenses: 'expense_date',
  cash_closings: 'closing_date',
  stock_closings: 'closing_date',
  point_ledger: 'customer_id'
} as const;
export type TableName = keyof typeof TABLES;
export const TABLE_NAMES = Object.keys(TABLES) as TableName[];

/** Ledger hanya ditambah, tidak pernah ditimpa. */
export const LEDGER_TABLES: TableName[] = [
  'ingredient_movements', 'variant_movements', 'transaction_items', 'transaction_payments',
  'order_payments', 'point_ledger', 'purchase_items', 'stock_opnames', 'productions', 'stock_closings', 'purchases'
];

export class BakpaoDB extends Dexie {
  users!: Table<User, string>;
  settings!: Table<Settings, string>;
  products!: Table<Product, string>;
  variants!: Table<Variant, string>;
  ingredients!: Table<Ingredient, string>;
  recipes!: Table<Recipe, string>;
  recipe_items!: Table<RecipeItem, string>;
  production_plans!: Table<ProductionPlan, string>;
  productions!: Table<Production, string>;
  ingredient_movements!: Table<IngredientMovement, string>;
  variant_movements!: Table<VariantMovement, string>;
  suppliers!: Table<Supplier, string>;
  purchases!: Table<Purchase, string>;
  purchase_items!: Table<PurchaseItem, string>;
  stock_opnames!: Table<StockOpname, string>;
  customers!: Table<Customer, string>;
  transactions!: Table<Transaction, string>;
  transaction_items!: Table<TransactionItem, string>;
  transaction_payments!: Table<TransactionPayment, string>;
  orders!: Table<Order, string>;
  order_items!: Table<OrderItem, string>;
  order_payments!: Table<OrderPayment, string>;
  consignments!: Table<Consignment, string>;
  expenses!: Table<Expense, string>;
  cash_closings!: Table<CashClosing, string>;
  stock_closings!: Table<StockClosing, string>;
  point_ledger!: Table<PointEntry, string>;
  outbox!: Table<OutboxEntry, number>;
  meta!: Table<Meta, string>;

  constructor(name = 'bakpao') {
    super(name);
    const schema: Record<string, string> = { outbox: '++seq, table, row_id', meta: '&key' };
    for (const t of TABLE_NAMES) schema[t] = ['&id', 'updated_at', TABLES[t]].filter(Boolean).join(', ');
    this.version(1).stores(schema);
  }
}

export const db = new BakpaoDB();

/** Baris yang tidak dihapus (soft delete). */
export const alive = <T extends Base>(rows: T[]) => rows.filter(r => !r.deleted_at);
