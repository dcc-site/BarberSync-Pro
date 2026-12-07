import { useLiveQuery } from 'dexie-react-hooks';
import { db } from '../db';
import { useData } from '../data';
import { dayOf, fmtQ, jam, rp, tgl, today } from '../util';
import { Empty, Icon, useApp, type IconName, type Tab } from '../ui';
import { OrderCard } from './Pesanan';
import { VoidSheet } from './Kasir';

const SHORT: [Tab, string, IconName][] = [['kasir', 'Kasir', 'cash'], ['pesanan', 'Pesanan', 'ord'], ['produksi', 'Produksi', 'prod'], ['stok', 'Stok', 'box'], ['laporan', 'Laporan', 'chart']];

/** Bakpao kecil untuk dirangkai di dalam SVG lain. */
const BunShape = ({ color }: { color: string }) => (
  <g>
    <path d="M9 44c0-15 11.5-27 26-27s26 12 26 27c0 4.5-3.5 7-8 7H17c-4.5 0-8-2.5-8-7z" fill="#fffaf4" />
    <path d="M9 44c0 4.5 3.5 7 8 7h36c4.5 0 8-2.5 8-7 0 1-1 2.5-3 3.2C52 48 18 48 12 47.2 10 46.5 9 45 9 44z" fill="#f1dcc8" />
    <g stroke="#ead4bf" strokeWidth="1.6" strokeLinecap="round" fill="none"><path d="M35 19c-1 5 0 9 0 9" /><path d="M27 21c1 4 4 7 6 8" /><path d="M43 21c-1 4-4 7-6 8" /></g>
    <path d="M17 33c2-6 6-9.5 11-11" stroke="#fff" strokeWidth="4.5" strokeLinecap="round" fill="none" />
    <circle cx="35" cy="29" r="5.2" fill={color} />
  </g>
);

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
      <div className="hero">
        <i className="dot" style={{ width: 120, height: 120, right: -30, top: -40 }} />
        <i className="dot" style={{ width: 14, height: 14, right: 120, top: 96 }} />
        <span>Pemasukan hari ini · {tgl(T)}</span>
        <b>{rp(s.revenue)}</b>
        <div className="meta"><em>{s.count} transaksi</em><em>Laba kasar {rp(s.gross)}</em></div>
        <svg className="art" viewBox="0 0 140 120" aria-hidden="true">
          <g transform="translate(46 34) scale(1.35)"><BunShape color="#ffc94d" /></g>
          <g transform="translate(6 52) scale(1.05)"><BunShape color="#7a9a3a" /></g>
        </svg>
      </div>
      <div className="shortcuts">
        {SHORT.map(([t, l, i]) => <button key={t} onClick={() => app.go(t)}><span className="ic"><Icon name={i} /></span>{l}</button>)}
      </div>
      {(backupDays === null || backupDays >= 7) && (
        <div className="promo">
          <span className="sp"><b>{backupDays === null ? 'Data belum pernah di-backup' : `Backup terakhir ${backupDays} hari lalu`}</b><span>Simpan salinan agar data toko aman.</span></span>
          <button className="btn sm" onClick={() => app.go('pengaturan')}>Backup</button>
        </div>
      )}
      <h3>Pesanan diambil hari ini <span className="tag">{todays.length}</span><button className="more" onClick={() => app.go('pesanan')}>Lihat semua</button></h3>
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
