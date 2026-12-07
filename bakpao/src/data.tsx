import { createContext, useContext, useMemo, type ReactNode } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { alive, db, TABLE_NAMES, type TableName } from './db';
import { derive, type Data, type Derived } from './logic';
import { Bun } from './ui';

const Ctx = createContext<Derived | null>(null);

/** Satu live query per tabel: tulis ke satu tabel hanya memuat ulang tabel itu. */
function useTable(t: TableName) {
  return useLiveQuery(async () => alive(await (db[t] as unknown as { toArray: () => Promise<never[]> }).toArray()), [t]);
}

export function DataProvider({ children }: { children: ReactNode }) {
  const parts = TABLE_NAMES.map(t => [t, useTable(t)] as const);
  const ready = parts.every(([, v]) => v !== undefined);
  const value = useMemo(
    () => (ready ? derive(Object.fromEntries(parts) as unknown as Data) : null),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    parts.map(([, v]) => v)
  );
  if (!value) return (
    <div className="splash"><div>
      <span style={{ display: 'inline-block', width: 110, height: 94 }}><Bun color="#ff5f8a" steam /></span>
      <h1>Bakpao</h1><p style={{ margin: 0, opacity: 0.9 }}>Menyiapkan data…</p>
    </div></div>
  );
  return <Ctx.Provider value={value}>{children}</Ctx.Provider>;
}

export function useData(): Derived {
  const v = useContext(Ctx);
  if (!v) throw new Error('DataProvider belum dipasang');
  return v;
}
