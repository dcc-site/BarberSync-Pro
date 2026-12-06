import { useState, useSyncExternalStore } from 'react';
import { checkout, priceLines, voidTransaction, type CartLine } from '../actions';
import type { PayMethod, Transaction } from '../db';
import { useData } from '../data';
import { REDEEM_POINTS, REDEEM_VALUE } from '../logic';
import { rp, sum } from '../util';
import { Bun, can, Empty, METHOD_LABEL, MoneyInput, Seg, useApp } from '../ui';

/* Keranjang disimpan di luar komponen agar tidak hilang saat pindah menu. */
interface Cart { items: Record<string, number>; itemDisc: Record<string, number>; customer: string }
let cart: Cart = { items: {}, itemDisc: {}, customer: '' };
const subs = new Set<() => void>();
const setCart = (c: Cart) => { cart = c; subs.forEach(f => f()); };
const useCart = () => useSyncExternalStore(f => { subs.add(f); return () => void subs.delete(f); }, () => cart);

export function Kasir() {
  const d = useData();
  const app = useApp();
  const c = useCart();
  const cust = c.customer ? d.customer.get(c.customer) : null;
  const lines: CartLine[] = Object.entries(c.items).filter(([, q]) => q > 0).map(([variant_id, qty]) => ({ variant_id, qty, discount: c.itemDisc[variant_id] || 0 }));
  const priced = priceLines(lines, d.variant, cust);
  const subtotal = sum(priced, l => l.line_total);
  const n = sum(lines, l => l.qty);

  const add = (vid: string, delta = 1) => {
    const q = (c.items[vid] || 0) + delta;
    if (delta > 0 && q > d.available(vid)) {
      app.toast(`Stok ${d.variant.get(vid)?.name} tidak cukup (tersedia ${Math.max(0, d.available(vid))})`);
      return;
    }
    const items = { ...c.items, [vid]: Math.max(0, q) };
    if (!items[vid]) delete items[vid];
    setCart({ ...c, items });
  };

  return (
    <>
      <div className="row" style={{ marginBottom: 12 }}>
        <select className="i" style={{ flex: 1 }} value={c.customer} onChange={e => setCart({ ...c, customer: e.target.value })} aria-label="Pembeli">
          <option value="">Pembeli umum</option>
          {[...d.customers].sort((a, b) => a.name.localeCompare(b.name)).map(x => <option key={x.id} value={x.id}>{x.name}{x.is_wholesale ? ' (grosir)' : ''}{x.is_member ? ` · ${d.customerPoints(x.id)} poin` : ''}</option>)}
        </select>
      </div>
      {cust?.is_wholesale && <p className="note">Harga grosir dipakai otomatis.</p>}
      <div className="grid">
        {d.activeVariants.map(v => {
          const a = d.available(v.id), q = c.items[v.id] || 0;
          return (
            <button key={v.id} className={'bun ' + (a - q <= 0 && !q ? 'out' : '')} onClick={() => add(v.id)} aria-label={`Tambah ${v.name}`}>
              {q > 0 && <span className="q">{q}</span>}
              <span className="s">{a <= 0 ? 'Habis' : 'Sisa ' + (a - q)}</span>
              <Bun color={v.color} />
              <b>{v.name}</b>
              <span className="pr">{rp(d.priceFor(v, cust))}</span>
            </button>
          );
        })}
        {!d.activeVariants.length && <Empty>Belum ada varian. Tambahkan di Pengaturan.</Empty>}
      </div>
      {n > 0 ? (
        <>
          <div className="card list" style={{ marginTop: 14 }}>
            {priced.map(l => {
              const v = d.variant.get(l.variant_id)!;
              return (
                <div className="it" key={l.variant_id}>
                  <button className="sp" style={{ border: 0, background: 'none', textAlign: 'left', padding: 0 }} onClick={() => app.sheet(<ItemDisc vid={l.variant_id} />)}>
                    <b>{v.name}</b><br />
                    <span className="mut">{rp(l.unit_price)}{l.discount ? ` · diskon ${rp(l.discount)}` : ' · ketuk untuk diskon'}</span>
                  </button>
                  <div className="step">
                    <button onClick={() => add(l.variant_id, -1)} aria-label={`Kurangi ${v.name}`}>−</button>
                    <span className="num" style={{ width: 28, textAlign: 'center', fontWeight: 700 }}>{l.qty}</span>
                    <button onClick={() => add(l.variant_id)} aria-label={`Tambah ${v.name}`}>+</button>
                  </div>
                </div>
              );
            })}
          </div>
          <div className="cartbar">
            <span className="sp"><span style={{ fontSize: 13, opacity: 0.8 }}>{n} bakpao</span><br /><b>{rp(subtotal)}</b></span>
            <button className="btn ghost sm" style={{ color: 'var(--bg)', borderColor: 'rgba(255,255,255,.3)' }} onClick={() => setCart({ items: {}, itemDisc: {}, customer: c.customer })}>Kosongkan</button>
            <button className="btn" onClick={() => app.sheet(<Pay />)}>Bayar</button>
          </div>
        </>
      ) : <p className="empty">Ketuk bakpao untuk menambah ke keranjang.</p>}
    </>
  );
}

function ItemDisc({ vid }: { vid: string }) {
  const d = useData();
  const app = useApp();
  const c = useCart();
  const [v, setV] = useState(c.itemDisc[vid] || 0);
  return (
    <>
      <h2>Diskon {d.variant.get(vid)?.name}</h2>
      <label className="f" htmlFor="idisc">Potongan untuk baris ini (Rp)</label>
      <MoneyInput id="idisc" value={v} onChange={setV} autoFocus />
      <div style={{ height: 14 }} />
      <button className="btn full" onClick={() => { setCart({ ...c, itemDisc: { ...c.itemDisc, [vid]: v } }); app.close(); }}>Simpan</button>
    </>
  );
}

function Pay() {
  const d = useData();
  const app = useApp();
  const c = useCart();
  const cust = c.customer ? d.customer.get(c.customer) : null;
  const [disc, setDisc] = useState(0);
  const [redeem, setRedeem] = useState(false);
  const [method, setMethod] = useState<PayMethod>('tunai');
  const [paid, setPaid] = useState(0);
  const [busy, setBusy] = useState(false);
  const lines: CartLine[] = Object.entries(c.items).map(([variant_id, qty]) => ({ variant_id, qty, discount: c.itemDisc[variant_id] || 0 }));
  const subtotal = sum(priceLines(lines, d.variant, cust), l => l.line_total);
  const total = Math.max(0, subtotal - disc - (redeem ? REDEEM_VALUE : 0));
  const pts = cust ? d.customerPoints(cust.id) : 0;
  const canPay = method !== 'tunai' || paid >= total;

  async function done() {
    setBusy(true);
    const { value: tx } = await app.run(() => checkout({ lines, customer_id: cust?.id ?? null, discount: disc, redeem, method, cash_received: method === 'tunai' ? paid : null, cashier_id: app.user.id }));
    setBusy(false);
    if (!tx) return;
    setCart({ items: {}, itemDisc: {}, customer: '' });
    app.sheet(<Receipt tx={tx} paid={method === 'tunai' ? paid : tx.total} />);
  }

  return (
    <>
      <h2>Pembayaran</h2>
      <div className="kpi hero" style={{ marginBottom: 10 }}><span>Total bayar</span><b>{rp(total)}</b></div>
      <label className="f" htmlFor="disc">Diskon transaksi (Rp)</label>
      <MoneyInput id="disc" value={disc} onChange={setDisc} />
      {cust?.is_member && pts >= REDEEM_POINTS && (
        <label className="cb"><input type="checkbox" checked={redeem} onChange={e => setRedeem(e.target.checked)} /> Tukar {REDEEM_POINTS} poin = potongan {rp(REDEEM_VALUE)} (punya {pts})</label>
      )}
      <label className="f">Metode bayar</label>
      <Seg value={method} onChange={setMethod} style={{ margin: 0 }} options={[['tunai', 'Tunai'], ['qris', 'QRIS'], ['transfer', 'Transfer']]} />
      {method === 'tunai' ? (
        <>
          <label className="f" htmlFor="paid">Uang diterima</label>
          <MoneyInput id="paid" value={paid} onChange={setPaid} />
          <div className="chips" style={{ marginTop: 8 }}>
            {[total, 10000, 20000, 50000, 100000].filter((v, i, a) => v >= total && a.indexOf(v) === i).map(v => (
              <button key={v} className="chip" onClick={() => setPaid(v)}>{v === total ? 'Uang pas' : rp(v)}</button>
            ))}
          </div>
          <div className="row" style={{ fontSize: 18, margin: '6px 0 14px' }}>
            <span className="sp">Kembalian</span>
            <b className="num" style={{ color: paid >= total ? 'var(--ok)' : 'var(--red)' }}>{paid >= total ? rp(paid - total) : 'Kurang ' + rp(total - paid)}</b>
          </div>
        </>
      ) : <p className="note" style={{ marginTop: 12 }}>Pastikan dana {METHOD_LABEL[method]} sudah masuk sebelum menyelesaikan.</p>}
      <button className="btn full" disabled={!canPay || busy} onClick={done}>Selesaikan transaksi</button>
    </>
  );
}

export function Receipt({ tx, paid }: { tx: Transaction; paid?: number }) {
  const d = useData();
  const app = useApp();
  const items = d.txItems(tx.id);
  const pay = d.txPays(tx.id)[0];
  const cust = tx.customer_id ? d.customer.get(tx.customer_id) : null;
  const received = paid ?? pay?.cash_received ?? tx.total;
  return (
    <>
      <h2>{tx.status === 'dibatalkan' ? 'Transaksi dibatalkan' : 'Transaksi selesai'}</h2>
      <div className="receipt">
        <div style={{ textAlign: 'center' }}>
          <b>{d.settings.store_name}</b><br />{d.settings.address}{d.settings.address && <br />}
          {tx.transaction_no} · {new Date(tx.transaction_at).toLocaleString('id-ID', { dateStyle: 'short', timeStyle: 'short' })}
        </div>
        <hr />
        {items.map(l => (
          <div key={l.id}>
            <div className="r"><span>{l.qty} × {d.variant.get(l.variant_id)?.name}</span><span>{rp(l.qty * l.unit_price)}</span></div>
            {l.discount > 0 && <div className="r"><span>  diskon</span><span>−{rp(l.discount)}</span></div>}
          </div>
        ))}
        {tx.discount > 0 && <div className="r"><span>Diskon</span><span>−{rp(tx.discount)}</span></div>}
        <hr />
        <div className="r"><b>Total</b><b>{rp(tx.total)}</b></div>
        {pay && <div className="r"><span>{METHOD_LABEL[pay.method]}</span><span>{rp(pay.method === 'tunai' ? received : tx.total)}</span></div>}
        {pay?.method === 'tunai' && <div className="r"><span>Kembali</span><span>{rp(received - tx.total)}</span></div>}
        {cust?.is_member && <div className="r"><span>Poin {cust.name}</span><span>{d.customerPoints(cust.id)}</span></div>}
      </div>
      <p className="note" style={{ marginTop: 10 }}>Struk tampil di layar. Cetak struk bisa ditambahkan setelah printer tersedia.</p>
      <button className="btn full" onClick={app.close}>Transaksi baru</button>
    </>
  );
}

export function VoidSheet({ id }: { id: string }) {
  const d = useData();
  const app = useApp();
  const [reason, setReason] = useState('');
  const t = d.transactions.find(x => x.id === id);
  if (!t) return null;
  if (!can(app.user.role, 'batal_transaksi')) return <><h2>Tidak diizinkan</h2><p>Hanya pemilik yang bisa membatalkan transaksi.</p></>;
  return (
    <>
      <h2>Batalkan {t.transaction_no}?</h2>
      <p>Stok bakpao dikembalikan dan transaksi ditandai batal. Poin member ikut dikembalikan.</p>
      <label className="f" htmlFor="vr">Alasan</label>
      <input className="i" id="vr" value={reason} onChange={e => setReason(e.target.value)} placeholder="Salah input" />
      <div style={{ height: 14 }} />
      <button className="btn full" onClick={async () => { if ((await app.run(() => voidTransaction(id, app.user, reason), `${t.transaction_no} dibatalkan, stok dikembalikan`)).ok) app.close(); }}>Ya, batalkan</button>
      <div style={{ height: 8 }} />
      <button className="btn ghost full" onClick={app.close}>Tidak</button>
    </>
  );
}
