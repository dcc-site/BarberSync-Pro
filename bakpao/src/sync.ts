import type { SupabaseClient } from '@supabase/supabase-js';
import { db, LEDGER_TABLES, TABLE_NAMES, type Base, type TableName } from './db';
import { deviceCode, deviceId, notifyChange, onChange, setDeviceCode } from './repo';

/* ---------- Konfigurasi server ---------- */
export interface ServerConfig { url: string; key: string }

export async function getServerConfig(): Promise<ServerConfig | null> {
  const m = await db.meta.get('server');
  const v = m?.value as ServerConfig | undefined;
  const url = v?.url || import.meta.env.VITE_SUPABASE_URL || '';
  const key = v?.key || import.meta.env.VITE_SUPABASE_ANON_KEY || '';
  return url && key ? { url, key } : null;
}
export async function setServerConfig(c: ServerConfig) {
  await db.meta.put({ key: 'server', value: c });
  client = null;
}

let client: Promise<SupabaseClient | null> | null = null;
export function supa(): Promise<SupabaseClient | null> {
  client ??= (async () => {
    const c = await getServerConfig();
    if (!c) return null;
    const { createClient } = await import('@supabase/supabase-js');
    return createClient(c.url, c.key, { auth: { persistSession: true, autoRefreshToken: true, storageKey: 'bakpao-auth' } });
  })().then(r => { if (!r) client = null; return r; });
  return client;
}

/** Hanya untuk tes: pakai klien tiruan. */
export function __setClient(c: unknown) {
  client = Promise.resolve(c as SupabaseClient);
}

/** Hubungkan perangkat dengan akun pemilik (email + kata sandi). */
export async function connectDevice(email: string, password: string) {
  const s = await supa();
  if (!s) throw new Error('Alamat server belum diisi');
  const { error } = await s.auth.signInWithPassword({ email, password });
  if (error) throw new Error(error.message === 'Invalid login credentials' ? 'Email atau kata sandi salah' : error.message);
  // Akun pertama yang terhubung otomatis menjadi pemilik toko di server.
  const { error: e2 } = await s.rpc('claim_store');
  if (e2) throw new Error(e2.message);
  await ensureUniqueDeviceCode(s);
  await db.meta.put({ key: 'connected_email', value: email });
  return syncNow();
}
/** Nomor transaksi unik: kode perangkat ini tidak boleh dipakai perangkat lain. */
async function ensureUniqueDeviceCode(s: SupabaseClient) {
  const { data, error } = await s.rpc('device_codes');
  if (error) throw new Error(error.message);
  const me = await deviceId();
  const others = new Set((data as { device_id: string; code: string }[]).filter(r => r.device_id !== me).map(r => r.code));
  let code = await deviceCode();
  if (!others.has(code)) return;
  for (let n = 1; others.has(code); n++) code = 'HP' + n;
  await setDeviceCode(code);
}

export async function disconnectDevice() {
  const s = await supa();
  await s?.auth.signOut();
  await db.meta.delete('connected_email');
  setStatus({ connected: false });
}
export async function connectedEmail() {
  return (await db.meta.get('connected_email'))?.value as string | undefined;
}

/* ---------- Status ---------- */
export interface SyncStatus { connected: boolean; online: boolean; syncing: boolean; queue: number; lastSync: string | null; error: string | null }
let status: SyncStatus = { connected: false, online: typeof navigator === 'undefined' ? true : navigator.onLine, syncing: false, queue: 0, lastSync: null, error: null };
const subs = new Set<(s: SyncStatus) => void>();
function setStatus(p: Partial<SyncStatus>) {
  status = { ...status, ...p };
  subs.forEach(f => f(status));
}
export const getStatus = () => status;
export const subscribeStatus = (f: (s: SyncStatus) => void) => {
  subs.add(f);
  return () => void subs.delete(f);
};
async function refreshQueue() {
  setStatus({ queue: await db.outbox.count() });
}

/* ---------- Kirim (outbox) ---------- */
const CHUNK = 500;

async function push(s: SupabaseClient) {
  const entries = await db.outbox.orderBy('seq').limit(2000).toArray();
  if (!entries.length) return 0;
  const maxSeq = entries[entries.length - 1].seq!;
  // Urutan tabel mengikuti ketergantungan (master dulu, lalu ledger).
  for (const t of TABLE_NAMES) {
    const ids = [...new Set(entries.filter(e => e.table === t).map(e => e.row_id))];
    if (!ids.length) continue;
    const rows = (await (db[t] as unknown as { bulkGet: (k: string[]) => Promise<(Base | undefined)[]> }).bulkGet(ids)).filter(Boolean) as (Base & { server_updated_at?: string })[];
    for (let i = 0; i < rows.length; i += CHUNK) {
      const chunk = rows.slice(i, i + CHUNK).map(({ server_updated_at: _s, ...r }) => r);
      const ledger = LEDGER_TABLES.includes(t);
      const { error } = await s.from(t).upsert(chunk, { onConflict: 'id', ignoreDuplicates: ledger });
      if (error) throw new Error(`${t}: ${error.message}`);
    }
  }
  await db.outbox.where('seq').belowOrEqual(maxSeq).delete();
  return entries.length;
}

/* ---------- Tarik perubahan sejak sinkron terakhir ---------- */
const TS_FIELDS = ['created_at', 'updated_at', 'deleted_at', 'occurred_at', 'transaction_at', 'pickup_at', 'paid_at', 'sent_at', 'settled_at'];
/** Samakan format waktu server (…+00:00, mikrodetik) dengan format lokal (toISOString). */
export function normalizeRow(r: Record<string, unknown>) {
  const out: Record<string, unknown> = { ...r };
  for (const k of TS_FIELDS) if (typeof out[k] === 'string') out[k] = new Date(out[k] as string).toISOString();
  return out as unknown as Base;
}

async function pull(s: SupabaseClient) {
  let changed = 0;
  for (const t of TABLE_NAMES) {
    const key = 'cursor:' + t;
    let cursor = ((await db.meta.get(key))?.value as string | undefined) ?? '1970-01-01T00:00:00Z';
    for (;;) {
      const { data, error } = await s.from(t).select('*').gt('server_updated_at', cursor).order('server_updated_at').limit(1000);
      if (error) throw new Error(`${t}: ${error.message}`);
      if (!data?.length) break;
      await db.transaction('rw', [db[t], db.meta], async () => {
        const table = db[t] as unknown as { bulkGet: (k: string[]) => Promise<(Base | undefined)[]>; bulkPut: (r: Base[]) => Promise<unknown> };
        const local = await table.bulkGet(data.map(r => r.id));
        const put: Base[] = [];
        data.forEach((raw, i) => {
          const r = normalizeRow(raw);
          const l = local[i];
          // Ledger: hanya ditambah. Master: yang terbaru menang (updated_at).
          if (!l || (!LEDGER_TABLES.includes(t) && r.updated_at >= l.updated_at)) put.push(r);
        });
        if (put.length) await table.bulkPut(put);
        changed += put.length;
        cursor = data[data.length - 1].server_updated_at;
        await db.meta.put({ key, value: cursor });
      });
      if (data.length < 1000) break;
    }
  }
  return changed;
}

let running: Promise<void> | null = null;
export async function syncNow(): Promise<void> {
  if (running) return running;
  running = (async () => {
    const online = navigator.onLine;
    setStatus({ online });
    const s = await supa();
    const session = s ? (await s.auth.getSession()).data.session : null;
    setStatus({ connected: !!session });
    if (!s || !session || !online) return refreshQueue();
    setStatus({ syncing: true, error: null });
    try {
      while ((await push(s)) > 0) { /* kirim sampai antrean habis */ }
      const n = await pull(s);
      const now = new Date().toISOString();
      await db.meta.put({ key: 'last_sync', value: now });
      setStatus({ lastSync: now, online: true });
      if (n) notifyChange();
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      setStatus({ error: msg, online: !/fetch|network/i.test(msg) });
    } finally {
      setStatus({ syncing: false });
      await refreshQueue();
    }
  })().finally(() => { running = null; });
  return running;
}

/** Jalankan sinkron otomatis: saat online, setelah perubahan lokal, dan berkala. */
export function startSync() {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const soon = (ms = 1500) => { clearTimeout(timer); timer = setTimeout(() => void syncNow(), ms); };
  const offChange = onChange(() => { void refreshQueue(); soon(); });
  const on = () => { setStatus({ online: true }); soon(200); };
  const off = () => setStatus({ online: false });
  window.addEventListener('online', on);
  window.addEventListener('offline', off);
  const iv = setInterval(() => void syncNow(), 30000);
  void db.meta.get('last_sync').then(m => setStatus({ lastSync: (m?.value as string) ?? null }));
  void syncNow();
  return () => { offChange(); window.removeEventListener('online', on); window.removeEventListener('offline', off); clearInterval(iv); clearTimeout(timer); };
}

/** Untuk pemulihan backup: semua baris dikirim ulang ke server (upsert idempoten). */
export async function queueAll(tables: TableName[] = TABLE_NAMES) {
  const now = new Date().toISOString();
  for (const t of tables) {
    const ids = (await (db[t] as unknown as { toCollection: () => { primaryKeys: () => Promise<string[]> } }).toCollection().primaryKeys());
    await db.outbox.bulkAdd(ids.map(row_id => ({ table: t, row_id, queued_at: now })));
  }
}
