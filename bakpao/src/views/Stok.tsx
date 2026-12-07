import { useState, type CSSProperties } from 'react';
import { closeStock, createConsignment, recordOpname, recordPurchase, saveIngredient, settleConsignment } from '../actions';
import type { Ingredient, PayMethod } from '../db';
import { useData } from '../data';
import { dayOf, fmtQ, num, rp, tgl, today } from '../util';
import { Bun, can, Cta, Empty, Hero, MoneyInput, Seg, Thumb, tint, useApp } from '../ui';

export function Stok() {
  const app = useApp();
  const owner = can(app.user.role, 'bahan');
  const [t, setT] = useState<'bakpao' | 'bahan' | 'titip'>('bakpao');
  return (
    <>
      <Seg value={t} onChange={setT} options={owner ? [['bakpao', 'Bakpao jadi'], ['bahan', 'Bahan baku'], ['titip', 'Titipan']] : [['bakpao', 'Bakpao jadi'], ['titip', 'Titipan']]} />
      {t === 'bakpao' ? <Bakpao /> : t === 'bahan' && owner ? <Bahan /> : <Titip />}
    </>
  );
}

function Bakpao() {
  const d = useData();
  const app = useApp();
  const closed = d.stock_closings.some(c => c.closing_date === today());
  const vs = d.activeVariants;
  const total = vs.reduce((a, v) => a + Math.max(0, d.available(v.id)), 0);
  const reserved = vs.reduce((a, v) => a + d.reserved(v.id), 0);
  const out = vs.filter(v => d.available(v.id) <= 0).length;
  return (
    <>
      <Hero label="Bakpao siap jual" value={`${total} pcs`} art={['#b07cc6', '#ffa07a']}
        meta={[`${vs.length} varian`, ...(reserved ? [`${reserved} dicadangkan`] : []), ...(out ? [`${out} habis`] : [])]} />
      <div className="sgrid">
        {vs.map(v => {
          const r = d.reserved(v.id), a = d.available(v.id);
          return (
            <div className={'stile' + (a <= 0 ? ' out' : '')} key={v.id} style={{ '--c': v.color } as CSSProperties}>
              <div className="pic"><Bun color={v.color} /><span><b>{Math.max(0, a)}</b>tersedia</span></div>
              <div className="nm"><span className="sp">{v.name}</span>{a <= 0 ? <span className="tag red">Habis</span> : a < 10 ? <span className="tag warn">Sedikit</span> : null}</div>
              <div className="sub">Fisik {d.stock(v.id)}{r ? ` · dipesan ${r}` : ''}</div>
            </div>
          );
        })}
      </div>
      {!vs.length && <div className="card"><Empty>Belum ada varian.</Empty></div>}
      <Cta onClick={() => app.sheet(<CloseStock />)}>Tutup stok harian</Cta>
      <p className="note" style={{ marginTop: 10 }}>{closed ? 'Stok hari ini sudah ditutup. Bisa ditutup lagi bila ada sisa baru. ' : ''}Catat sisa bakpao di akhir hari: dijual ulang besok atau dibuang.</p>
    </>
  );
}

function CloseStock() {
  const d = useData();
  const app = useApp();
  const vs = d.activeVariants.filter(v => d.stock(v.id) > 0);
  const [b, setB] = useState<Record<string, string>>({});
  async function save() {
    const r = await app.run(() => closeStock(vs.map(v => ({ variant_id: v.id, discarded_qty: Math.round(num(b[v.id])) }))));
    if (!r.ok) return;
    app.toast(r.value ? `${r.value} bakpao dibuang, sisanya dijual ulang` : 'Semua sisa dijual ulang besok');
    app.close();
  }
  return (
    <>
      <h2>Tutup stok harian</h2>
      <p className="info">Isi berapa sisa yang dibuang. Sisanya dijual ulang besok.</p>
      <div className="card list">
        {vs.map(v => (
          <div className="it" key={v.id}>
            <Thumb small color={v.color} />
            <span className="sp"><b>{v.name}</b><br /><span className="mut">Sisa {d.stock(v.id)}</span></span>
            <div style={{ width: 100 }}>
              <label className="f" htmlFor={'cb-' + v.id} style={{ margin: '0 0 2px', fontSize: 12 }}>Dibuang</label>
              <input className="i" id={'cb-' + v.id} inputMode="numeric" value={b[v.id] ?? ''} placeholder="0" onChange={e => setB({ ...b, [v.id]: e.target.value })} />
            </div>
          </div>
        ))}
        {!vs.length && <Empty>Tidak ada sisa.</Empty>}
      </div>
      <Cta onClick={save}>Simpan</Cta>
    </>
  );
}

function Bahan() {
  const d = useData();
  const app = useApp();
  const low = d.ingredients.filter(i => d.ingredientStock(i.id) < i.min_stock).length;
  const value = d.ingredients.reduce((a, i) => a + Math.max(0, d.ingredientStock(i.id)) * i.last_purchase_price, 0);
  return (
    <>
      <div className="mini">
        <div><b>{d.ingredients.length}</b><span>bahan</span></div>
        <div className={low ? 'warn' : 'ok'}><b>{low}</b><span>menipis</span></div>
        <div><b>{rp(value).replace('Rp', '').trim()}</b><span>nilai stok (Rp)</span></div>
      </div>
      <div className="row" style={{ marginBottom: 14 }}>
        <button className="btn" style={{ flex: 1 }} onClick={() => app.sheet(<Buy />)} disabled={!d.ingredients.length}>Catat pembelian</button>
        <button className="btn sec" style={{ flex: 1 }} onClick={() => app.sheet(<Opname />)} disabled={!d.ingredients.length}>Stok opname</button>
      </div>
      <div className="card list">
        {d.ingredients.map(i => {
          const st = d.ingredientStock(i.id);
          const pct = Math.max(0, Math.min(100, i.min_stock ? (st / (i.min_stock * 2)) * 100 : 100));
          const lo = st < i.min_stock;
          return (
            <button className="it ing" key={i.id} onClick={() => app.sheet(<IngEdit ing={i} />)}>
              <span className="av sm" style={{ '--c': tint(i.name) } as CSSProperties}>{i.name.slice(0, 1).toUpperCase()}</span>
              <span className="sp">
                <span className="row"><b className="sp">{i.name}</b><span className="num"><b>{fmtQ(st)}</b> {i.unit}</span></span>
                <span className={'bar thin ' + (lo ? 'red' : '')}><i style={{ width: pct + '%' }} /></span>
                <span className="mut">{lo ? <span className="tag warn">Menipis</span> : null} Min {fmtQ(i.min_stock)} · {i.supplier_id ? d.supplier.get(i.supplier_id)?.name : 'supplier –'} · {rp(i.last_purchase_price)}/{i.unit}</span>
              </span>
            </button>
          );
        })}
        {!d.ingredients.length && <Empty>Belum ada bahan.</Empty>}
      </div>
      <button className="btn ghost full" onClick={() => app.sheet(<IngEdit />)}>+ Tambah bahan</button>
      <PurchaseHistory />
    </>
  );
}

function PurchaseHistory() {
  const d = useData();
  const rows = [...d.purchases].sort((a, b) => b.created_at.localeCompare(a.created_at)).slice(0, 10);
  if (!rows.length) return null;
  return (
    <>
      <h3>Pembelian terakhir</h3>
      <div className="card list">
        {rows.map(p => (
          <div className="it" key={p.id}>
            <span className="sp">{tgl(p.purchase_date)} <span className="mut">{p.supplier_id ? d.supplier.get(p.supplier_id)?.name : ''}</span><br />
              <span className="mut">{d.purchase_items.filter(i => i.purchase_id === p.id).map(i => `${fmtQ(i.qty)} ${d.ingredient.get(i.ingredient_id)?.unit} ${d.ingredient.get(i.ingredient_id)?.name}`).join(', ')}</span></span>
            <span className="num">{rp(p.total)}</span>
          </div>
        ))}
      </div>
    </>
  );
}

function IngEdit({ ing }: { ing?: Ingredient }) {
  const d = useData();
  const app = useApp();
  const [f, setF] = useState({ name: ing?.name || '', unit: ing?.unit || 'kg', min: ing ? String(ing.min_stock).replace('.', ',') : '', price: ing?.last_purchase_price || 0, supplier: ing?.supplier_id || '' });
  async function save() {
    const r = await app.run(() => saveIngredient({ id: ing?.id, name: f.name, unit: f.unit, min_stock: num(f.min), last_purchase_price: f.price, supplier_id: f.supplier || null }), 'Bahan disimpan');
    if (r.ok) app.close();
  }
  return (
    <>
      <h2>{ing ? 'Ubah bahan' : 'Bahan baru'}</h2>
      <label className="f" htmlFor="in">Nama</label><input className="i" id="in" value={f.name} onChange={e => setF({ ...f, name: e.target.value })} />
      <div className="row">
        <div style={{ flex: 1 }}><label className="f" htmlFor="iu">Satuan</label><input className="i" id="iu" value={f.unit} onChange={e => setF({ ...f, unit: e.target.value })} list="units" /></div>
        <div style={{ flex: 1 }}><label className="f" htmlFor="im">Stok minimum</label><input className="i" id="im" inputMode="decimal" value={f.min} onChange={e => setF({ ...f, min: e.target.value })} /></div>
      </div>
      <datalist id="units"><option value="kg" /><option value="gram" /><option value="liter" /><option value="ml" /><option value="butir" /><option value="pcs" /></datalist>
      <label className="f" htmlFor="ip">Harga beli terakhir per satuan</label><MoneyInput id="ip" value={f.price} onChange={price => setF({ ...f, price })} />
      <label className="f" htmlFor="is">Supplier</label>
      <select className="i" id="is" value={f.supplier} onChange={e => setF({ ...f, supplier: e.target.value })}>
        <option value="">–</option>{d.suppliers.map(s => <option key={s.id} value={s.id}>{s.name}</option>)}
      </select>
      <div style={{ height: 14 }} />
      <Cta onClick={save}>Simpan</Cta>
    </>
  );
}

function Buy() {
  const d = useData();
  const app = useApp();
  const first = d.ingredients[0];
  const [iid, setIid] = useState(first.id);
  const [qty, setQty] = useState('');
  const [price, setPrice] = useState(first.last_purchase_price);
  const [sup, setSup] = useState(first.supplier_id ? d.supplier.get(first.supplier_id)?.name || '' : '');
  const [method, setMethod] = useState<PayMethod>('tunai');
  const pick = (id: string) => {
    const i = d.ingredient.get(id)!;
    setIid(id); setPrice(i.last_purchase_price); setSup(i.supplier_id ? d.supplier.get(i.supplier_id)?.name || '' : '');
  };
  const ing = d.ingredient.get(iid)!;
  async function save() {
    const q = num(qty);
    const r = await app.run(() => recordPurchase([{ ingredient_id: iid, qty: q, unit_price: price }], sup, method, app.user.id), `${ing.name} +${fmtQ(q)} ${ing.unit}`);
    if (r.ok) app.close();
  }
  return (
    <>
      <h2>Catat pembelian bahan</h2>
      <label className="f" htmlFor="bi">Bahan</label>
      <select className="i" id="bi" value={iid} onChange={e => pick(e.target.value)}>{d.ingredients.map(i => <option key={i.id} value={i.id}>{i.name} ({i.unit})</option>)}</select>
      <div className="row">
        <div style={{ flex: 1 }}><label className="f" htmlFor="bq">Jumlah ({ing.unit})</label><input className="i" id="bq" inputMode="decimal" value={qty} onChange={e => setQty(e.target.value)} /></div>
        <div style={{ flex: 1 }}><label className="f" htmlFor="bp">Harga per {ing.unit}</label><MoneyInput id="bp" value={price} onChange={setPrice} /></div>
      </div>
      <label className="f" htmlFor="bs">Supplier</label>
      <input className="i" id="bs" value={sup} onChange={e => setSup(e.target.value)} list="sups" />
      <datalist id="sups">{d.suppliers.map(s => <option key={s.id} value={s.name} />)}</datalist>
      <label className="f" htmlFor="bm">Dibayar dengan</label>
      <select className="i" id="bm" value={method} onChange={e => setMethod(e.target.value as PayMethod)}><option value="tunai">Tunai dari laci</option><option value="transfer">Transfer</option><option value="qris">QRIS</option></select>
      <div className="card summary" style={{ marginTop: 14 }}><div className="r total" style={{ border: 0, margin: 0, padding: 0 }}><span>Total</span><span>{rp(num(qty) * price)}</span></div></div>
      <p className="note">Pembelian juga tercatat sebagai pengeluaran kategori Bahan.</p>
      <Cta onClick={save}>Simpan pembelian · {rp(num(qty) * price)}</Cta>
    </>
  );
}

function Opname() {
  const d = useData();
  const app = useApp();
  const [v, setV] = useState<Record<string, string>>(() => Object.fromEntries(d.ingredients.map(i => [i.id, String(Math.round(d.ingredientStock(i.id) * 100) / 100).replace('.', ',')])));
  async function save() {
    const r = await app.run(() => recordOpname(d.ingredients.map(i => ({ ingredient_id: i.id, physical_qty: num(v[i.id]) })), app.user.id));
    if (!r.ok) return;
    app.toast(r.value ? `${r.value} bahan disesuaikan` : 'Semua sesuai, tidak ada selisih');
    app.close();
  }
  return (
    <>
      <h2>Stok opname</h2>
      <p className="info">Isi hasil hitung fisik. Selisih tercatat di laporan.</p>
      <div className="card list">
        {d.ingredients.map(i => (
          <div className="it" key={i.id}>
            <span className="sp"><b>{i.name}</b><br /><span className="mut">Sistem {fmtQ(d.ingredientStock(i.id))} {i.unit}</span></span>
            <input className="i num" style={{ width: 100 }} inputMode="decimal" value={v[i.id]} onChange={e => setV({ ...v, [i.id]: e.target.value })} aria-label={'Fisik ' + i.name} />
          </div>
        ))}
      </div>
      <Cta onClick={save}>Simpan opname</Cta>
    </>
  );
}

function Titip() {
  const d = useData();
  const app = useApp();
  const list = [...d.consignments].sort((a, b) => Number(!!a.settled_at) - Number(!!b.settled_at) || b.sent_at.localeCompare(a.sent_at)).slice(0, 50);
  return (
    <>
      <Cta onClick={() => app.sheet(<TitipNew />)}>Titip ke warung</Cta>
      <div style={{ height: 14 }} />
      {list.map(t => {
        const v = d.variant.get(t.variant_id);
        return (
          <div className="card" key={t.id}>
            <div className="row">
              <Thumb small color={v?.color || '#f0567e'} />
              <span className="sp"><b>{t.outlet_name}</b><br /><span className="mut">{tgl(dayOf(t.sent_at))} · {t.qty} {v?.name}</span></span>
              {t.settled_at ? <span className="tag ok">Selesai</span> : <span className="tag warn">Dititip</span>}
            </div>
            {t.settled_at
              ? <div style={{ marginTop: 6 }}>Laku {t.sold_qty}, kembali {t.returned_qty} · {rp(t.sold_qty * (v?.wholesale_price || 0))}</div>
              : <button className="btn sm sec" style={{ marginTop: 10 }} onClick={() => app.sheet(<TitipDone id={t.id} />)}>Catat hasil titipan</button>}
          </div>
        );
      })}
      {!list.length && <div className="card"><Empty>Belum ada titipan.</Empty></div>}
    </>
  );
}

function TitipNew() {
  const d = useData();
  const app = useApp();
  const [w, setW] = useState('');
  const [vid, setVid] = useState(d.activeVariants[0]?.id || '');
  const [q, setQ] = useState('10');
  const outlets = [...new Set(d.consignments.map(c => c.outlet_name))];
  async function save() {
    const r = await app.run(() => createConsignment(w, vid, Math.round(num(q))), 'Titipan disimpan');
    if (r.ok) app.close();
  }
  return (
    <>
      <h2>Titip ke warung</h2>
      <label className="f" htmlFor="tw">Nama warung / reseller</label>
      <input className="i" id="tw" value={w} onChange={e => setW(e.target.value)} placeholder="Warung Bu Tini" list="outlets" />
      <datalist id="outlets">{outlets.map(o => <option key={o} value={o} />)}</datalist>
      <label className="f" htmlFor="tv">Varian</label>
      <select className="i" id="tv" value={vid} onChange={e => setVid(e.target.value)}>{d.activeVariants.map(v => <option key={v.id} value={v.id}>{v.name} (tersedia {d.available(v.id)})</option>)}</select>
      <label className="f" htmlFor="tq">Jumlah</label>
      <input className="i" id="tq" inputMode="numeric" value={q} onChange={e => setQ(e.target.value)} />
      <p className="note" style={{ marginTop: 8 }}>Stok keluar saat dititip. Yang laku dihitung dengan harga grosir.</p>
      <Cta onClick={save}>Simpan titipan</Cta>
    </>
  );
}

function TitipDone({ id }: { id: string }) {
  const d = useData();
  const app = useApp();
  const t = d.consignments.find(c => c.id === id)!;
  const v = d.variant.get(t.variant_id);
  const [sold, setSold] = useState(String(t.qty));
  const [method, setMethod] = useState<PayMethod>('tunai');
  const s = Math.min(t.qty, Math.round(num(sold)));
  async function save() {
    const r = await app.run(() => settleConsignment(id, s, method, app.user.id));
    if (!r.ok || !r.value) return;
    app.toast(`Laku ${r.value.sold}, ${r.value.returned} kembali ke stok`);
    app.close();
  }
  return (
    <>
      <h2>Hasil titipan</h2>
      <p className="mut">{t.outlet_name} · {t.qty} {v?.name}</p>
      <label className="f" htmlFor="tl">Laku terjual</label>
      <input className="i" id="tl" inputMode="numeric" value={sold} onChange={e => setSold(e.target.value)} />
      <label className="f" htmlFor="tm">Uang diterima lewat</label>
      <select className="i" id="tm" value={method} onChange={e => setMethod(e.target.value as PayMethod)}><option value="tunai">Tunai</option><option value="qris">QRIS</option><option value="transfer">Transfer</option></select>
      <p className="row" style={{ fontSize: 17 }}><span className="sp">Setoran ({rp(v?.wholesale_price || 0)} × {s})</span><b className="num">{rp(s * (v?.wholesale_price || 0))}</b></p>
      <p className="note">Sisa {t.qty - s} kembali ke stok toko.</p>
      <Cta onClick={save}>Simpan</Cta>
    </>
  );
}
