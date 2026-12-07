import { db, TABLE_NAMES, type TableName } from './db';
import { notifyChange } from './repo';
import { queueAll } from './sync';
import { download, today } from './util';

export const BACKUP_FORMAT = 'bakpao-backup';

export async function exportBackup() {
  const data: Record<string, unknown[]> = {};
  for (const t of TABLE_NAMES) data[t] = await (db[t] as unknown as { toArray: () => Promise<unknown[]> }).toArray();
  return { format: BACKUP_FORMAT, version: 1, exported_at: new Date().toISOString(), tables: data };
}

export async function downloadBackup() {
  const b = await exportBackup();
  download(`backup-bakpao-${today()}.json`, JSON.stringify(b), 'application/json');
  await db.meta.put({ key: 'last_backup', value: b.exported_at });
  notifyChange();
}

/** Pulihkan: data di perangkat ini diganti isi backup, lalu dikirim ulang ke server. */
export async function restoreBackup(json: string) {
  let b: { format?: string; tables?: Record<string, unknown[]> };
  try { b = JSON.parse(json); } catch { throw new Error('File backup tidak valid'); }
  if (b.format !== BACKUP_FORMAT || !b.tables) throw new Error('Bukan file backup aplikasi ini');
  const tables = TABLE_NAMES.filter(t => Array.isArray(b.tables![t]));
  if (!tables.includes('users') || !b.tables.users.length) throw new Error('Backup tidak berisi pengguna');
  await db.transaction('rw', [...TABLE_NAMES.map(t => db[t]), db.outbox, db.meta], async () => {
    for (const t of TABLE_NAMES) await db[t].clear();
    for (const t of tables) await (db[t as TableName] as unknown as { bulkPut: (r: unknown[]) => Promise<unknown> }).bulkPut(b.tables![t]);
    await db.outbox.clear();
    for (const k of await db.meta.toCollection().primaryKeys()) if (k.startsWith('cursor:') || k.startsWith('counter:')) await db.meta.delete(k);
    await queueAll(tables);
  });
  notifyChange();
}
