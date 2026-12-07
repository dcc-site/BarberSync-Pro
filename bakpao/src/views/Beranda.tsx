import { useLiveQuery } from 'dexie-react-hooks';
import { db } from '../db';
import { useData } from '../data';
import { dayOf, fmtQ, jam, rp, tgl, today } from '../util';
import { Empty, useApp } from '../ui';
import { OrderCard } from './Pesanan';
import { VoidSheet } from './Kasir';

export function Beranda() {
  const d = useData();
  const app = useApp();
  const T = today();
  const s = d.summary(T, T);
  const todays = d.orders.filter(o => dayOf(o.pickup_at) === T && !['diambil', 'batal'].includes(o.status)).sort((a, b) => a.pickup_at.localeCompare(b.pickup_at));
  const late = d.orders.filter(o => dayOf(o.pickup_at) < T && !['diambil', 'batal'].includes(o.status));
  const low = d.ingredients.filter(i => d.ingredientStock(i.id) < i.min_stock);
  const out = d.activeVariants.filter(v => d.available(v.id) <= 0);
  const lastBackup = useLiveQuery(() => db.meta.get('last_backup'))?.value as string | undefined;
  const backupDays = lastBackup ? Math.floor((Date.now() - new Date(lastBackup).getTime()) / 864e5) : null;
  const recent = d.transactions.filter(t => dayOf(t.transaction_at) === T).sort((a, b) => b.transaction_at.localeCompare(a.transaction_at)).slice(0, 5);

  return (
    <>
      <p className="note">{tgl(T)}</p>
      <div className="kpis">
        <div className="kpi hero"><span>Pemasukan hari ini</span><b>{rp(s.revenue)}</b></div>
        <div className="kpi"><span>Laba kasar</span><b>{rp(s.gross)}</b></div>
        <div className="kpi"><span>Transaksi</span><b>{s.count}</b></div>
      </div>
      {(backupDays === null || backupDays >= 7) && (
        <div className="card row" style={{ background: 'var(--warnS)', borderColor: 'transparent' }}>
          <span className="sp"><b>{backupDays === null ? 'Belum pernah backup.' : `Backup terakhir ${backupDays} hari lalu.`}</b><br /><span className="mut">Simpan salinan data agar aman.</span></span>
          <button className="btn sm" onClick={() => app.go('pengaturan')}>Backup</button>
        </div>
      )}
      <h3>Pesanan diambil hari ini ({todays.length})</h3>
      {todays.length ? todays.map(o => <OrderCard key={o.id} o={o} />) : <div className="card"><Empty>Tidak ada pesanan hari ini.</Empty></div>}
      {late.length > 0 && <><h3>Pesanan lewat jadwal ({late.length})</h3>{late.map(o => <OrderCard key={o.id} o={o} />)}</>}
      <h3>Perlu perhatian</h3>
      <div className="card list">
        {out.map(v => <div className="it" key={v.id}><span className="tag red">Habis</span><span className="sp">{v.name}</span><span className="mut">bakpao jadi</span></div>)}
        {low.map(i => <div className="it" key={i.id}><span className="tag warn">Menipis</span><span className="sp">{i.name}</span><span className="num mut">{fmtQ(d.ingredientStock(i.id))} / min {fmtQ(i.min_stock)} {i.unit}</span></div>)}
        {!out.length && !low.length && <Empty>Semua stok aman.</Empty>}
      </div>
      <h3>Transaksi terakhir</h3>
      <div className="card list">
        {recent.map(t => (
          <div className="it" key={t.id}>
            <span className="sp"><b>{t.transaction_no}</b> <span className="mut">{jam(t.transaction_at)} · {(d.txPays(t.id)[0]?.method || '').toUpperCase()}</span>{t.status === 'dibatalkan' && <> <span className="tag red">Batal</span></>}</span>
            <span className="num">{rp(t.total)}</span>
            {t.status === 'selesai' && <button className="btn sm ghost" onClick={() => app.sheet(<VoidSheet id={t.id} />)}>Batalkan</button>}
          </div>
        ))}
        {!recent.length && <Empty>Belum ada.</Empty>}
      </div>
    </>
  );
}
