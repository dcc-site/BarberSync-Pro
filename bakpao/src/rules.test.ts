import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { alive, db, TABLE_NAMES, type User } from './db';
import * as A from './actions';
import { derive, type Data } from './logic';
import { setupStore } from './seed';
import { exportBackup, restoreBackup } from './backup';
import { buildXlsx } from './xlsx';
import { today } from './util';

async function snapshot() {
  const d: Record<string, unknown[]> = {};
  for (const t of TABLE_NAMES) d[t] = alive(await (db[t] as unknown as { toArray: () => Promise<never[]> }).toArray());
  return derive(d as unknown as Data);
}

let owner: User, seller: User;
let V: Record<string, string>;

beforeEach(async () => {
  await db.delete();
  await db.open();
  await setupStore({ store_name: 'Uji', owner_name: 'Pak Hadi', owner_pin: '1234', seller_name: 'Rina', seller_pin: '0000', demo: true });
  const users = await db.users.toArray();
  owner = users.find(u => u.role === 'pemilik')!;
  seller = users.find(u => u.role === 'penjual')!;
  V = Object.fromEntries((await db.variants.toArray()).map(v => [v.name, v.id]));
});

describe('stok bakpao (ledger)', () => {
  it('data contoh sesuai prototipe', async () => {
    const d = await snapshot();
    expect(d.stock(V['Ayam'])).toBe(96);
    expect(d.stock(V['Kacang merah'])).toBe(0);
    expect(d.reserved(V['Ayam'])).toBe(60); // 40 + 20 dari pesanan aktif
    expect(d.available(V['Ayam'])).toBe(36);
  });

  it('penjualan mengurangi stok, kasir menolak melebihi tersedia', async () => {
    await A.checkout({ lines: [{ variant_id: V['Ayam'], qty: 6 }], customer_id: null, discount: 0, redeem: false, method: 'tunai', cash_received: 50000, cashier_id: seller.id });
    let d = await snapshot();
    expect(d.stock(V['Ayam'])).toBe(90);
    await expect(A.checkout({ lines: [{ variant_id: V['Ayam'], qty: 31 }], customer_id: null, discount: 0, redeem: false, method: 'qris', cash_received: null, cashier_id: seller.id }))
      .rejects.toThrow(/tidak cukup/);
    d = await snapshot();
    expect(d.stock(V['Ayam'])).toBe(90);
  });

  it('pembatalan hanya pemilik, stok dibalik', async () => {
    const tx = await A.checkout({ lines: [{ variant_id: V['Keju'], qty: 3 }], customer_id: null, discount: 0, redeem: false, method: 'tunai', cash_received: 21000, cashier_id: seller.id });
    await expect(A.voidTransaction(tx.id, seller, '')).rejects.toThrow(/pemilik/);
    await A.voidTransaction(tx.id, owner, 'salah input');
    const d = await snapshot();
    expect(d.stock(V['Keju'])).toBe(13);
    expect(d.transactions.find(t => t.id === tx.id)!.status).toBe('dibatalkan');
    expect(d.summary(today(), today()).txIds.has(tx.id)).toBe(false);
  });

  it('diskon item dan transaksi, uang kurang ditolak', async () => {
    await expect(A.checkout({ lines: [{ variant_id: V['Ayam'], qty: 2 }], customer_id: null, discount: 0, redeem: false, method: 'tunai', cash_received: 10000, cashier_id: seller.id })).rejects.toThrow(/kurang/);
    const tx = await A.checkout({ lines: [{ variant_id: V['Ayam'], qty: 2, discount: 1000 }], customer_id: null, discount: 2000, redeem: false, method: 'tunai', cash_received: 20000, cashier_id: seller.id });
    expect(tx.subtotal).toBe(13000);
    expect(tx.total).toBe(11000);
  });
});

describe('pelanggan, grosir, poin', () => {
  it('grosir otomatis memakai harga grosir; member dapat & tukar poin', async () => {
    const cs = await db.customers.toArray();
    const dewi = cs.find(c => c.name === 'Katering Dewi')!; // grosir + member
    const tx = await A.checkout({ lines: [{ variant_id: V['Ayam'], qty: 10 }], customer_id: dewi.id, discount: 0, redeem: false, method: 'transfer', cash_received: null, cashier_id: seller.id });
    expect(tx.total).toBe(60000);
    let d = await snapshot();
    expect(d.customerPoints(dewi.id)).toBe(60);
    await A.checkout({ lines: [{ variant_id: V['Ayam'], qty: 10 }], customer_id: dewi.id, discount: 0, redeem: false, method: 'transfer', cash_received: null, cashier_id: seller.id });
    d = await snapshot();
    expect(d.customerPoints(dewi.id)).toBe(120);
    const t3 = await A.checkout({ lines: [{ variant_id: V['Cokelat'], qty: 4 }], customer_id: dewi.id, discount: 0, redeem: true, method: 'tunai', cash_received: 20000, cashier_id: seller.id });
    expect(t3.total).toBe(10000); // 4 × 5.000 − 10.000
    d = await snapshot();
    expect(d.customerPoints(dewi.id)).toBe(120 - 100 + 10);
  });
});

describe('pesanan', () => {
  it('pesanan mencadangkan stok, harus lunas sebelum diambil', async () => {
    const sari = (await db.customers.toArray()).find(c => c.name === 'Bu Sari')!;
    const o = await A.createOrder({ customer_id: sari.id, pickup_at: new Date().toISOString(), items: [{ variant_id: V['Cokelat'], qty: 10 }], dp: 20000, dp_method: 'tunai', created_by: seller.id });
    let d = await snapshot();
    expect(o.total).toBe(60000);
    expect(d.reserved(V['Cokelat'])).toBe(40); // 30 pesanan contoh + 10
    expect(d.stock(V['Cokelat'])).toBe(58);
    await A.setOrderStatus(o.id, 'siap');
    await expect(A.setOrderStatus(o.id, 'diambil')).rejects.toThrow(/lunas/);
    await A.payOrder(o.id, 40000, 'qris');
    await A.setOrderStatus(o.id, 'diambil');
    d = await snapshot();
    expect(d.stock(V['Cokelat'])).toBe(48);
    expect(d.reserved(V['Cokelat'])).toBe(30);
    const s = d.summary(today(), today());
    expect(s.orderIn).toBe(60000);
  });

  it('batal melepas cadangan', async () => {
    const o = (await db.orders.toArray()).find(x => x.status === 'dipesan')!;
    await A.setOrderStatus(o.id, 'batal');
    const d = await snapshot();
    expect(d.reserved(V['Ayam'])).toBe(40);
  });
});

describe('produksi dan bahan', () => {
  it('bahan berkurang ceil(rencana/hasil) × takaran, bakpao bertambah hasil jadi', async () => {
    let d = await snapshot();
    const tp = d.ingredients.find(i => i.name === 'Tepung terigu')!;
    const ay = d.ingredients.find(i => i.name === 'Daging ayam')!;
    const tp0 = d.ingredientStock(tp.id), ay0 = d.ingredientStock(ay.id);
    await A.recordProduction([{ variant_id: V['Ayam'], planned_qty: 45, produced_qty: 58, failed_qty: 2 }], owner.id);
    d = await snapshot();
    expect(d.ingredientStock(tp.id)).toBeCloseTo(tp0 - 2 * 1);
    expect(d.ingredientStock(ay.id)).toBeCloseTo(ay0 - 2 * 1.1);
    expect(d.stock(V['Ayam'])).toBe(96 + 58);
  });

  it('HPP = (bahan + overhead) / hasil', async () => {
    const d = await snapshot();
    // Ayam: tepung 12.000 + gula 0,15×16.000 + ragi 22×90 + mentega 0,08×28.000 + ayam 1,1×42.000 + overhead 9.000, ÷ 30
    const expected = (12000 + 2400 + 1980 + 2240 + 46200 + 9000) / 30;
    expect(d.hpp(V['Ayam'])).toBeCloseTo(expected);
  });

  it('pembelian menambah stok, harga terakhir, dan pengeluaran Bahan', async () => {
    let d = await snapshot();
    const kj = d.ingredients.find(i => i.name === 'Keju cheddar')!;
    const st0 = d.ingredientStock(kj.id);
    await A.recordPurchase([{ ingredient_id: kj.id, qty: 2, unit_price: 98000 }], 'Toko Baru', 'tunai', owner.id);
    d = await snapshot();
    expect(d.ingredientStock(kj.id)).toBeCloseTo(st0 + 2);
    expect(d.ingredient.get(kj.id)!.last_purchase_price).toBe(98000);
    expect(d.expenses.some(e => e.category === 'Bahan' && e.amount === 196000 && e.expense_date === today())).toBe(true);
    expect(d.suppliers.some(s => s.name === 'Toko Baru')).toBe(true);
  });

  it('opname mencatat selisih dan menyesuaikan stok', async () => {
    let d = await snapshot();
    const tp = d.ingredients.find(i => i.name === 'Tepung terigu')!;
    const n = await A.recordOpname([{ ingredient_id: tp.id, physical_qty: 17.5 }], owner.id);
    expect(n).toBe(1);
    d = await snapshot();
    expect(d.ingredientStock(tp.id)).toBeCloseTo(17.5);
    expect(d.stock_opnames[0].difference).toBeCloseTo(-0.5);
  });
});

describe('bakpao jadi', () => {
  it('tutup stok harian membuang sebagian', async () => {
    await A.closeStock([{ variant_id: V['Polos'], discarded_qty: 4 }]);
    const d = await snapshot();
    expect(d.stock(V['Polos'])).toBe(30);
  });

  it('titipan: stok keluar, laku harga grosir, sisa kembali', async () => {
    const c = await A.createConsignment('Warung Bu Tini', V['Ayam'], 10);
    let d = await snapshot();
    expect(d.stock(V['Ayam'])).toBe(86);
    await A.settleConsignment(c.id, 7, 'tunai', seller.id);
    d = await snapshot();
    expect(d.stock(V['Ayam'])).toBe(89);
    const s = d.summary(today(), today());
    expect(s.tx.some(t => t.total === 42000)).toBe(true);
  });
});

describe('keuangan', () => {
  it('kas seharusnya = kas awal + tunai masuk − pengeluaran tunai', async () => {
    let d = await snapshot();
    const before = d.expectedCash(today(), 200000);
    await A.checkout({ lines: [{ variant_id: V['Ayam'], qty: 1 }], customer_id: null, discount: 0, redeem: false, method: 'tunai', cash_received: 10000, cashier_id: seller.id });
    await A.checkout({ lines: [{ variant_id: V['Ayam'], qty: 1 }], customer_id: null, discount: 0, redeem: false, method: 'qris', cash_received: null, cashier_id: seller.id });
    await A.addExpense({ category: 'Kemasan', amount: 5000, method: 'tunai', note: '', created_by: owner.id });
    await A.addExpense({ category: 'Listrik', amount: 50000, method: 'transfer', note: '', created_by: owner.id });
    d = await snapshot();
    const after = d.expectedCash(today(), 200000);
    expect(after.expected - before.expected).toBe(7000 - 5000);
  });
});

describe('sinkron & backup', () => {
  it('setiap penulisan masuk outbox', async () => {
    await db.outbox.clear();
    await A.checkout({ lines: [{ variant_id: V['Ayam'], qty: 1 }], customer_id: null, discount: 0, redeem: false, method: 'qris', cash_received: null, cashier_id: seller.id });
    const tables = new Set((await db.outbox.toArray()).map(e => e.table));
    expect([...tables].sort()).toEqual(['transaction_items', 'transaction_payments', 'transactions', 'variant_movements']);
  });

  it('backup dapat dipulihkan', async () => {
    const b = await exportBackup();
    const n = await db.transactions.count();
    await A.checkout({ lines: [{ variant_id: V['Ayam'], qty: 1 }], customer_id: null, discount: 0, redeem: false, method: 'qris', cash_received: null, cashier_id: seller.id });
    await restoreBackup(JSON.stringify(b));
    expect(await db.transactions.count()).toBe(n);
    expect(await db.outbox.count()).toBeGreaterThan(n);
    await expect(restoreBackup('{"x":1}')).rejects.toThrow();
  });

  it('nomor transaksi berprefiks kode perangkat', async () => {
    const tx = await A.checkout({ lines: [{ variant_id: V['Ayam'], qty: 1 }], customer_id: null, discount: 0, redeem: false, method: 'qris', cash_received: null, cashier_id: seller.id });
    expect(tx.transaction_no).toMatch(/^HP1-\d{4}$/);
    const nos = (await db.transactions.toArray()).map(t => t.transaction_no);
    expect(new Set(nos).size).toBe(nos.length);
  });
});

describe('ekspor Excel', () => {
  it('menghasilkan file xlsx yang valid', () => {
    const bytes = buildXlsx([{ name: 'Ringkasan', rows: [['A', 'B'], ['Teks & <tanda>', 12345]] }]);
    const dir = mkdtempSync(join(tmpdir(), 'xlsx-'));
    const f = join(dir, 'a.xlsx');
    writeFileSync(f, bytes);
    const out = execFileSync('python3', ['-I', '-c', 'import zipfile,sys;z=zipfile.ZipFile(sys.argv[1]);assert z.testzip() is None;print(z.read("xl/worksheets/sheet1.xml").decode())', f]).toString();
    expect(out).toContain('12345');
    expect(out).toContain('Teks &amp; &lt;tanda&gt;');
  });
});
