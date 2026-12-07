import { useLiveQuery } from 'dexie-react-hooks';
import { db } from '../db';
import { useData } from '../data';
import { dayOf, fmtQ, jam, rp, tgl, today } from '../util';
import { Empty, Hero, Icon, useApp, type IconName, type Tab } from '../ui';
import { OrderCard } from './Pesanan';
import { VoidSheet } from './Kasir';

const SHORT: [Tab, string, IconName][] = [['kasir', 'Kasir', 'cash'], ['pesanan', 'Pesanan', 'ord'], ['produksi', 'Produksi', 'prod'], ['stok', 'Stok', 'box'], ['laporan', 'Laporan', 'chart']];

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
      <Hero label={<>Pemasukan hari ini · {tgl(T)}</>} value={rp(s.revenue)} meta={[`${s.count} transaksi`, `Laba kasar ${rp(s.gross)}`]} />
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
