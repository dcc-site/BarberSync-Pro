import { db, TABLE_NAMES, type Base, type TableName } from './db';
import { nowIso, uuid } from './util';

let deviceIdCache = '';
let deviceCodeCache = '';

export async function deviceId(): Promise<string> {
  if (deviceIdCache) return deviceIdCache;
  const m = await db.meta.get('device_id');
  if (m) return (deviceIdCache = String(m.value));
  deviceIdCache = uuid();
  await db.meta.put({ key: 'device_id', value: deviceIdCache });
  return deviceIdCache;
}

export async function deviceCode(): Promise<string> {
  if (deviceCodeCache) return deviceCodeCache;
  const m = await db.meta.get('device_code');
  deviceCodeCache = m ? String(m.value) : 'HP1';
  return deviceCodeCache;
}
export async function setDeviceCode(code: string) {
  deviceCodeCache = code.toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 6) || 'HP1';
  await db.meta.put({ key: 'device_code', value: deviceCodeCache });
}

/** Hanya untuk tes: lupakan identitas perangkat (meniru perangkat baru). */
export function __resetDevice() {
  deviceIdCache = '';
  deviceCodeCache = '';
}

export type New<T extends Base> = Omit<T, keyof Base> & Partial<Base>;

/** Lengkapi kolom dasar untuk baris baru. */
export async function stamp<T extends Base>(row: New<T>): Promise<T> {
  const now = nowIso();
  return {
    id: row.id ?? uuid(),
    // Hindari await non-Dexie bila sudah tersimpan (menjaga transaksi IndexedDB tetap hidup).
    device_id: row.device_id ?? (deviceIdCache || (await deviceId())),
    created_at: row.created_at ?? now,
    updated_at: now,
    deleted_at: row.deleted_at ?? null,
    ...row
  } as T;
}

/** Semua tabel yang ikut dalam satu transaksi tulis. */
const ALL = [...TABLE_NAMES.map(t => db[t]), db.outbox, db.meta];

/**
 * Jalankan penulisan secara atomik. Semua `put`/`insert` di dalamnya
 * masuk antrean outbox untuk dikirim ke server.
 */
export function write<R>(fn: () => Promise<R>): Promise<R> {
  return db.transaction('rw', ALL, async () => await fn()).then(r => {
    notifyChange();
    return r;
  });
}

/** Tambah baris baru (juga dipakai untuk ledger). */
export async function insert<T extends Base>(table: TableName, row: New<T>): Promise<T> {
  const full = await stamp<T>(row);
  await (db[table] as unknown as { put: (r: T) => Promise<unknown> }).put(full);
  await db.outbox.add({ table, row_id: full.id, queued_at: nowIso() });
  return full;
}

/** Ubah baris master (yang terbaru menang berdasarkan updated_at). */
export async function update<T extends Base>(table: TableName, id: string, patch: Partial<T>): Promise<void> {
  const t = db[table] as unknown as { get: (id: string) => Promise<T | undefined>; put: (r: T) => Promise<unknown> };
  const cur = await t.get(id);
  if (!cur) throw new Error('Data tidak ditemukan');
  await t.put({ ...cur, ...patch, updated_at: nowIso() });
  await db.outbox.add({ table, row_id: id, queued_at: nowIso() });
}

/** Hapus = isi deleted_at. */
export const remove = (table: TableName, id: string) => update(table, id, { deleted_at: nowIso() } as Partial<Base>);

/** Nomor berurutan per perangkat: HP1-0001, PO-0001 (perangkat lain: PO-2-0001). */
export async function nextNo(kind: 'tx' | 'po'): Promise<string> {
  const code = deviceCodeCache || (await deviceCode());
  const prefix = kind === 'tx' ? code + '-' : code === 'HP1' ? 'PO-' : 'PO-' + code.replace(/^HP/, '') + '-';
  const key = 'counter:' + prefix;
  const m = await db.meta.get(key);
  let n = typeof m?.value === 'number' ? m.value : 0;
  if (!m) {
    const rows = kind === 'tx' ? await db.transactions.toArray() : await db.orders.toArray();
    for (const r of rows) {
      const no = 'transaction_no' in r ? r.transaction_no : r.order_no;
      if (no.startsWith(prefix)) n = Math.max(n, parseInt(no.slice(prefix.length)) || 0);
    }
  }
  n += 1;
  await db.meta.put({ key, value: n });
  return prefix + String(n).padStart(4, '0');
}

/* ---- Pemberitahuan perubahan (untuk status antrean sinkron) ---- */
const listeners = new Set<() => void>();
export const onChange = (f: () => void) => {
  listeners.add(f);
  return () => void listeners.delete(f);
};
export const notifyChange = () => listeners.forEach(f => f());
