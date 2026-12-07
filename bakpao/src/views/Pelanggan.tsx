import { useState, type CSSProperties } from 'react';
import { saveCustomer } from '../actions';
import { useData } from '../data';
import { REDEEM_POINTS, REDEEM_VALUE } from '../logic';
import { dayOf, rp, sum, tgl } from '../util';
import { can, Chips, Cta, Empty, Hero, Thumb, tint, useApp } from '../ui';

export function Pelanggan() {
  const d = useData();
  const app = useApp();
  const [q, setQ] = useState('');
  const [f, setF] = useState<'semua' | 'member' | 'grosir'>('semua');
  const s = q.toLowerCase();
  const txCount = new Map<string, number>();
  for (const t of d.transactions) if (t.customer_id && t.status === 'selesai') txCount.set(t.customer_id, (txCount.get(t.customer_id) || 0) + 1);
  const members = d.customers.filter(c => c.is_member).length;
  const grosir = d.customers.filter(c => c.is_wholesale).length;
  const list = d.customers
    .filter(c => f === 'semua' || (f === 'member' ? c.is_member : c.is_wholesale))
    .filter(c => c.name.toLowerCase().includes(s) || c.phone.includes(s))
    .sort((a, b) => a.name.localeCompare(b.name));
  return (
    <>
      <Hero tone="peach" label="Pelanggan terdaftar" value={`${d.customers.length} orang`} art={['#6fa8dc', '#f0567e']}
        meta={[`${members} member`, `${grosir} grosir`]} />
      <div className="search">
        <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" aria-hidden="true"><circle cx="11" cy="11" r="6.5" /><path d="M20 20l-4-4" /></svg>
        <input placeholder="Cari nama atau nomor HP" value={q} onChange={e => setQ(e.target.value)} aria-label="Cari pelanggan" />
        <button className="add" onClick={() => app.sheet(<CustEdit />)} aria-label="Pelanggan baru">+</button>
      </div>
      <Chips value={f} onChange={setF} options={[['semua', 'Semua'], ['member', 'Member'], ['grosir', 'Grosir']]} />
      <div className="card list">
        {list.map(c => (
          <button key={c.id} className="it ing" onClick={() => app.sheet(<CustOpen id={c.id} />)} style={{ alignItems: 'center' }}>
            <span className="av sm" style={{ '--c': tint(c.name) } as CSSProperties}>{c.name.slice(0, 1).toUpperCase()}</span>
            <span className="sp"><b>{c.name}</b><br /><span className="mut">{c.phone || '-'} · {txCount.get(c.id) || 0} transaksi</span></span>
            <span className="tags">
              {c.is_wholesale && <span className="tag">Grosir</span>}
              {c.is_member && <span className="tag ok">{d.customerPoints(c.id)} poin</span>}
            </span>
          </button>
        ))}
        {!list.length && <Empty>Tidak ditemukan.</Empty>}
      </div>
      <div className="promo">
        <span className="sp"><b>Program member</b><span>1 poin tiap belanja Rp1.000. {REDEEM_POINTS} poin = potongan {rp(REDEEM_VALUE)}.</span></span>
      </div>
    </>
  );
}

function CustEdit({ id }: { id?: string }) {
  const d = useData();
  const app = useApp();
  const c = id ? d.customer.get(id) : undefined;
  const owner = can(app.user.role, 'grosir');
  const [f, setF] = useState({ name: c?.name || '', phone: c?.phone || '', is_wholesale: c?.is_wholesale || false, is_member: c?.is_member ?? true });
  async function save() {
    // Penjual tidak boleh mengubah status grosir.
    const is_wholesale = owner ? f.is_wholesale : (c?.is_wholesale ?? false);
    const r = await app.run(() => saveCustomer({ id, ...f, is_wholesale }), 'Pelanggan disimpan');
    if (r.ok) app.close();
  }
  return (
    <>
      <h2>{c ? 'Ubah pelanggan' : 'Pelanggan baru'}</h2>
      <label className="f" htmlFor="cn">Nama</label><input className="i" id="cn" value={f.name} onChange={e => setF({ ...f, name: e.target.value })} />
      <label className="f" htmlFor="ch">Nomor HP</label><input className="i" id="ch" inputMode="tel" value={f.phone} onChange={e => setF({ ...f, phone: e.target.value })} />
      {owner && <label className="cb"><input type="checkbox" checked={f.is_wholesale} onChange={e => setF({ ...f, is_wholesale: e.target.checked })} /> Pelanggan grosir</label>}
      <label className="cb"><input type="checkbox" checked={f.is_member} onChange={e => setF({ ...f, is_member: e.target.checked })} /> Member (kumpulkan poin)</label>
      <div style={{ height: 14 }} />
      <Cta onClick={save}>Simpan</Cta>
    </>
  );
}

function CustOpen({ id }: { id: string }) {
  const d = useData();
  const app = useApp();
  const c = d.customer.get(id);
  if (!c) return null;
  const tx = d.transactions.filter(t => t.customer_id === id).sort((a, b) => b.transaction_at.localeCompare(a.transaction_at));
  const orders = d.orders.filter(o => o.customer_id === id && o.status === 'diambil');
  const tot = sum(tx.filter(t => t.status === 'selesai'), t => t.total) + sum(orders, o => o.total);
  const pts = d.customerPoints(id);
  const first = (vid?: string) => d.variant.get(vid || '')?.color || '#f0567e';
  return (
    <>
      <div className="profile">
        <span className="av lg" style={{ '--c': tint(c.name) } as CSSProperties}>{c.name.slice(0, 1).toUpperCase()}</span>
        <h2>{c.name}</h2>
        <p className="mut">{c.phone || 'Tanpa nomor HP'}</p>
        <div className="row" style={{ justifyContent: 'center' }}>
          {c.is_wholesale && <span className="tag">Grosir</span>}
          {c.is_member ? <span className="tag ok">Member</span> : <span className="tag">Bukan member</span>}
        </div>
      </div>
      <div className="mini">
        <div><b>{rp(tot).replace('Rp', '').trim()}</b><span>belanja (Rp)</span></div>
        <div><b>{tx.filter(t => t.status === 'selesai').length + orders.length}</b><span>pembelian</span></div>
        <div className={c.is_member ? 'ok' : ''}><b>{c.is_member ? pts : '–'}</b><span>poin</span></div>
      </div>
      {c.is_member && (
        <div className="card">
          <div className="row"><b className="sp">{pts >= REDEEM_POINTS ? 'Poin bisa ditukar di kasir' : `${REDEEM_POINTS - (pts % REDEEM_POINTS)} poin lagi`}</b><span className="mut">potongan {rp(REDEEM_VALUE)}</span></div>
          <span className="bar thin"><i style={{ width: Math.min(100, (pts / REDEEM_POINTS) * 100) + '%' }} /></span>
        </div>
      )}
      <h3>Riwayat pembelian</h3>
      <div className="card list">
        {tx.slice(0, 15).map(t => (
          <div className="it" key={t.id}>
            <Thumb small color={first(d.txItems(t.id)[0]?.variant_id)} />
            <span className="sp">{tgl(dayOf(t.transaction_at))} {t.status === 'dibatalkan' && <span className="tag red">Batal</span>}<br /><span className="mut">{d.txItems(t.id).map(l => l.qty + ' ' + d.variant.get(l.variant_id)?.name).join(', ')}</span></span>
            <span className="num">{rp(t.total)}</span>
          </div>
        ))}
        {orders.slice(0, 10).map(o => (
          <div className="it" key={o.id}>
            <Thumb small color={first(d.orderItems(o.id)[0]?.variant_id)} />
            <span className="sp">{tgl(dayOf(o.pickup_at))} <span className="tag">{o.order_no}</span><br /><span className="mut">{d.orderItems(o.id).map(l => l.qty + ' ' + d.variant.get(l.variant_id)?.name).join(', ')}</span></span>
            <span className="num">{rp(o.total)}</span>
          </div>
        ))}
        {!tx.length && !orders.length && <Empty>Belum ada pembelian.</Empty>}
      </div>
      <button className="btn sec full" onClick={() => app.sheet(<CustEdit id={id} />)}>Ubah data</button>
    </>
  );
}
