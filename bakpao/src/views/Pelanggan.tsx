import { useState } from 'react';
import { saveCustomer } from '../actions';
import { useData } from '../data';
import { REDEEM_POINTS, REDEEM_VALUE } from '../logic';
import { dayOf, rp, sum, tgl } from '../util';
import { can, Empty, useApp } from '../ui';

export function Pelanggan() {
  const d = useData();
  const app = useApp();
  const [q, setQ] = useState('');
  const s = q.toLowerCase();
  const txCount = new Map<string, number>();
  for (const t of d.transactions) if (t.customer_id && t.status === 'selesai') txCount.set(t.customer_id, (txCount.get(t.customer_id) || 0) + 1);
  const list = d.customers.filter(c => c.name.toLowerCase().includes(s) || c.phone.includes(s)).sort((a, b) => a.name.localeCompare(b.name));
  return (
    <>
      <div className="row" style={{ marginBottom: 12 }}>
        <input className="i" style={{ flex: 1 }} placeholder="Cari nama atau nomor HP" value={q} onChange={e => setQ(e.target.value)} aria-label="Cari pelanggan" />
        <button className="btn" onClick={() => app.sheet(<CustEdit />)}>+ Baru</button>
      </div>
      <div className="card list">
        {list.map(c => (
          <button key={c.id} className="it" style={{ width: '100%', border: 0, borderBottom: '1px solid var(--line)', background: 'none', textAlign: 'left' }} onClick={() => app.sheet(<CustOpen id={c.id} />)}>
            <span className="av">{c.name[0]}</span>
            <span className="sp"><b>{c.name}</b><br /><span className="mut">{c.phone || '-'} · {txCount.get(c.id) || 0} transaksi</span></span>
            {c.is_wholesale && <span className="tag">Grosir</span>}
            {c.is_member && <span className="tag ok">{d.customerPoints(c.id)} poin</span>}
          </button>
        ))}
        {!list.length && <Empty>Tidak ditemukan.</Empty>}
      </div>
      <p className="note">Member dapat 1 poin per Rp1.000. {REDEEM_POINTS} poin bisa ditukar potongan {rp(REDEEM_VALUE)}.</p>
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
      <div style={{ height: 10 }} />
      <button className="btn full" onClick={save}>Simpan</button>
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
  return (
    <>
      <h2>{c.name}</h2>
      <p className="mut">{c.phone || '-'}</p>
      <div className="row" style={{ marginBottom: 10 }}>
        {c.is_wholesale && <span className="tag">Grosir</span>}
        {c.is_member ? <span className="tag ok">Member · {d.customerPoints(id)} poin</span> : <span className="tag">Bukan member</span>}
      </div>
      <div className="kpi" style={{ marginBottom: 10 }}><span>Total belanja</span><b>{rp(tot)}</b></div>
      <h3>Riwayat pembelian</h3>
      <div className="list">
        {tx.slice(0, 15).map(t => (
          <div className="it" key={t.id}>
            <span className="sp">{tgl(dayOf(t.transaction_at))} {t.status === 'dibatalkan' && <span className="tag red">Batal</span>}<br /><span className="mut">{d.txItems(t.id).map(l => l.qty + ' ' + d.variant.get(l.variant_id)?.name).join(', ')}</span></span>
            <span className="num">{rp(t.total)}</span>
          </div>
        ))}
        {orders.slice(0, 10).map(o => (
          <div className="it" key={o.id}>
            <span className="sp">{tgl(dayOf(o.pickup_at))} <span className="tag">{o.order_no}</span><br /><span className="mut">{d.orderItems(o.id).map(l => l.qty + ' ' + d.variant.get(l.variant_id)?.name).join(', ')}</span></span>
            <span className="num">{rp(o.total)}</span>
          </div>
        ))}
        {!tx.length && !orders.length && <Empty>Belum ada pembelian.</Empty>}
      </div>
      <div style={{ height: 10 }} />
      <button className="btn sec full" onClick={() => app.sheet(<CustEdit id={id} />)}>Ubah data</button>
    </>
  );
}
