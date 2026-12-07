import 'fake-indexeddb/auto';
import { describe, expect, it, vi } from 'vitest';
import { db, LEDGER_TABLES } from './db';
import * as A from './actions';
import { setupStore } from './seed';
import { __resetDevice } from './repo';
import { __setClient, syncNow, getStatus } from './sync';

/** Server tiruan: meniru PostgREST + trigger (LWW, ledger hanya ditambah, server_updated_at). */
function fakeServer() {
  const tables = new Map<string, Map<string, Record<string, unknown>>>();
  let clock = Date.parse('2026-01-01T00:00:00Z');
  const tick = () => new Date(clock++).toISOString().replace('Z', '+00:00');
  const tbl = (t: string) => tables.get(t) ?? tables.set(t, new Map()).get(t)!;
  const client = {
    auth: { getSession: async () => ({ data: { session: { user: { id: 'u' } } } }) },
    rpc: async () => ({ data: [], error: null }),
    from(t: string) {
      return {
        async upsert(rows: Record<string, unknown>[], opt: { ignoreDuplicates?: boolean }) {
          for (const r of rows) {
            const cur = tbl(t).get(r.id as string);
            if (cur && (opt.ignoreDuplicates || LEDGER_TABLES.includes(t as never))) continue;
            if (cur && Date.parse(r.updated_at as string) < Date.parse(cur.updated_at as string)) continue;
            // Server mengembalikan waktu dengan format +00:00
            const stored: Record<string, unknown> = { ...r, server_updated_at: tick() };
            for (const k of ['created_at', 'updated_at', 'transaction_at', 'occurred_at']) if (typeof stored[k] === 'string') stored[k] = (stored[k] as string).replace('Z', '+00:00');
            tbl(t).set(r.id as string, stored);
          }
          return { error: null };
        },
        select() {
          let gt = '', lim = 1000;
          const q = {
            gt(_c: string, v: string) { gt = v; return q; },
            order() { return q; },
            limit(n: number) { lim = n; return q; },
            then(res: (v: unknown) => void) {
              const data = [...tbl(t).values()]
                .filter(r => Date.parse(r.server_updated_at as string) > Date.parse(gt))
                .sort((a, b) => Date.parse(a.server_updated_at as string) - Date.parse(b.server_updated_at as string))
                .slice(0, lim);
              res({ data, error: null });
            }
          };
          return q;
        }
      };
    }
  };
  return { client, tables };
}

describe('sinkron', () => {
  it('data dari perangkat A sampai utuh di perangkat baru', async () => {
    vi.stubGlobal('navigator', { onLine: true });
    const srv = fakeServer();
    __setClient(srv.client);
    await setupStore({ store_name: 'Uji', owner_name: 'P', owner_pin: '1234', seller_name: 'R', seller_pin: '0000', demo: true });
    const v = (await db.variants.toArray()).find(x => x.name === 'Keju')!;
    const seller = (await db.users.toArray()).find(u => u.role === 'penjual')!;
    await A.checkout({ lines: [{ variant_id: v.id, qty: 3 }], customer_id: null, discount: 0, redeem: false, method: 'tunai', cash_received: 21000, cashier_id: seller.id });
    const counts = { tx: await db.transactions.count(), mv: await db.variant_movements.count() };
    await syncNow();
    expect(getStatus().error).toBeNull();
    expect(await db.outbox.count()).toBe(0);
    expect(srv.tables.get('transactions')!.size).toBe(counts.tx);

    // Perangkat baru: database kosong, tarik semua dari server.
    db.close();
    await db.delete();
    await db.open();
    __resetDevice();
    await syncNow();
    expect(await db.transactions.count()).toBe(counts.tx);
    expect(await db.variant_movements.count()).toBe(counts.mv);
    const t = (await db.transactions.toArray())[0];
    expect(t.transaction_at).toMatch(/Z$/);

    // Perubahan master yang lebih baru menang, yang lama diabaikan.
    await A.saveVariant({ id: v.id, name: 'Keju', price: 8000, wholesale_price: 7000, color: v.color, active: true });
    await syncNow();
    const stale = { ...srv.tables.get('variants')!.get(v.id)!, price: 1, updated_at: '2020-01-01T00:00:00Z' };
    await srv.client.from('variants').upsert([stale], {});
    expect(srv.tables.get('variants')!.get(v.id)!.price).toBe(8000);
    vi.unstubAllGlobals();
  });
});
