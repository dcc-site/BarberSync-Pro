import { useState, useSyncExternalStore } from 'react';
import { checkout, priceLines, voidTransaction, type CartLine } from '../actions';
import type { PayMethod, Transaction } from '../db';
import { useData } from '../data';
import { REDEEM_POINTS, REDEEM_VALUE } from '../logic';
import { rp, sum } from '../util';
import { Arrow, Bun, can, Check, Cta, Empty, METHOD_LABEL, MoneyInput, Thumb, useApp } from '../ui';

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
            <button key={v.id} className={'bun ' + (a - q <= 0 && !q ? 'out' : '')} style={{ '--c': v.color } as React.CSSProperties} onClick={() => add(v.id)} aria-label={`Tambah ${v.name}`}>
              {q > 0 && <span className="q">{q}</span>}
              <span className={'s' + (a - q > 0 && a - q < 10 ? ' low' : '')}>{a <= 0 ? 'Habis' : 'Sisa ' + (a - q)}</span>
              <span className="pic"><Bun color={v.color} /></span>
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
                  <Thumb color={v.color} small />
                  <button className="sp" style={{ border: 0, background: 'none', textAlign: 'left', padding: 0 }} onClick={() => app.sheet(<ItemDisc vid={l.variant_id} />)}>
                    <b>{v.name}</b><br />
                    <span className="price" style={{ fontSize: 14 }}>{rp(l.unit_price)}</span>
                    <span className="mut" style={{ fontSize: 12.5 }}>{l.discount ? ` · diskon ${rp(l.discount)}` : ' · ketuk untuk diskon'}</span>
                  </button>
                  <div className="step">
                    <button onClick={() => add(l.variant_id, -1)} aria-label={`Kurangi ${v.name}`}>−</button>
                    <span className="q num">{l.qty}</span>
                    <button onClick={() => add(l.variant_id)} aria-label={`Tambah ${v.name}`}>+</button>
                  </div>
                </div>
              );
            })}
          </div>
          <div className="cartbar">
            <span className="sp"><span style={{ fontSize: 13, opacity: 0.9, fontWeight: 600 }}>{n} bakpao</span><br /><b>{rp(subtotal)}</b></span>
            <button className="btn ghost sm" onClick={() => setCart({ items: {}, itemDisc: {}, customer: c.customer })}>Kosongkan</button>
            <button className="btn" onClick={() => app.sheet(<Pay />)}>Bayar <Arrow /></button>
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

  const priced = priceLines(lines, d.variant, cust);
  const itemDisc = sum(priced, l => l.discount);
  return (
    <>
      <h2>Keranjang</h2>
      {cust && <p className="note" style={{ textAlign: 'center', marginTop: -6 }}>{cust.name}{cust.is_wholesale ? ' · harga grosir' : ''}{cust.is_member ? ` · ${pts} poin` : ''}</p>}
      <div className="card list">
        {priced.map(l => {
          const v = d.variant.get(l.variant_id)!;
          return (
            <div className="it" key={l.variant_id}>
              <Thumb color={v.color} />
              <span className="sp"><b>{v.name}</b><br /><span className="mut">{l.qty} × </span><span className="price" style={{ fontSize: 14 }}>{rp(l.unit_price)}</span></span>
              <b className="num">{rp(l.line_total)}</b>
            </div>
          );
        })}
      </div>
      <label className="f" htmlFor="disc">Diskon transaksi (Rp)</label>
      <MoneyInput id="disc" value={disc} onChange={setDisc} />
      {cust?.is_member && pts >= REDEEM_POINTS && (
        <label className="cb"><input type="checkbox" checked={redeem} onChange={e => setRedeem(e.target.checked)} /> Tukar {REDEEM_POINTS} poin = potongan {rp(REDEEM_VALUE)}</label>
      )}
      <label className="f">Metode bayar</label>
      <div className="opt" role="radiogroup">
        {(['tunai', 'qris', 'transfer'] as PayMethod[]).map(m => (
          <button key={m} role="radio" aria-checked={method === m} className={method === m ? 'on' : ''} onClick={() => setMethod(m)}>
            {METHOD_LABEL[m]}<small>{m === 'tunai' ? 'uang di laci' : m === 'qris' ? 'scan kode' : 'ke rekening'}</small>
          </button>
        ))}
      </div>
      {method === 'tunai' ? (
        <>
          <label className="f" htmlFor="paid">Uang diterima</label>
          <MoneyInput id="paid" value={paid} onChange={setPaid} />
          <div className="chips" style={{ marginTop: 8 }}>
            {[total, 10000, 20000, 50000, 100000].filter((v, i, a) => v >= total && a.indexOf(v) === i).map(v => (
              <button key={v} className={'chip ' + (paid === v ? 'on' : '')} onClick={() => setPaid(v)}>{v === total ? 'Uang pas' : rp(v)}</button>
            ))}
          </div>
        </>
      ) : <p className="note" style={{ marginTop: 12 }}>Pastikan dana {METHOD_LABEL[method]} sudah masuk sebelum menyelesaikan.</p>}
      <h3 style={{ marginTop: 14 }}>Ringkasan</h3>
      <div className="card summary">
        <div className="r"><span>Subtotal</span><span className="v num">{rp(subtotal + itemDisc)}</span></div>
        {itemDisc > 0 && <div className="r"><span>Diskon item</span><span className="v num">−{rp(itemDisc)}</span></div>}
        {disc > 0 && <div className="r"><span>Diskon</span><span className="v num">−{rp(disc)}</span></div>}
        {redeem && <div className="r"><span>Tukar poin</span><span className="v num">−{rp(REDEEM_VALUE)}</span></div>}
        <div className="r total"><span>Total</span><span className="num">{rp(total)}</span></div>
        {method === 'tunai' && <div className="r"><span>Kembalian</span><b className="num" style={{ color: paid >= total ? 'var(--ok)' : 'var(--red)' }}>{paid >= total ? rp(paid - total) : 'Kurang ' + rp(total - paid)}</b></div>}
      </div>
      <Cta disabled={!canPay || busy} onClick={done}>Bayar · {rp(total)}</Cta>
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
      {tx.status === 'selesai' && <div className="done-badge"><Check /></div>}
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
      <Cta onClick={app.close}>Transaksi baru</Cta>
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
