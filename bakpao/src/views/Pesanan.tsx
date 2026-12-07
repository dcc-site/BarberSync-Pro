import { useState, type CSSProperties } from 'react';
import { createOrder, NEXT_STATUS, payOrder, saveCustomer, setOrderStatus } from '../actions';
import type { Order, PayMethod } from '../db';
import { useData } from '../data';
import { addDays, dayOf, jam, localIso, rp, tgl, today, waNumber } from '../util';
import { Chips, Cta, Empty, METHOD_LABEL, MoneyInput, Stepper, Thumb, tint, useApp } from '../ui';

export const STATUS: Record<Order['status'], [string, string]> = {
  dipesan: ['Dipesan', ''], diproduksi: ['Diproduksi', 'warn'], siap: ['Siap diambil', 'ok'], diambil: ['Sudah diambil', 'ok'], batal: ['Batal', 'red']
};

const STEPS: Order['status'][] = ['dipesan', 'diproduksi', 'siap', 'diambil'];
const STEP_LABEL = ['Dipesan', 'Diproduksi', 'Siap', 'Diambil'];

/** Pelacak status pesanan. */
export function Track({ status }: { status: Order['status'] }) {
  const cur = STEPS.indexOf(status);
  return (
    <div className="track" aria-label={'Status: ' + STATUS[status][0]}>
      <span className="fill" style={{ width: `${(Math.max(0, cur) / 3) * 75}%` }} />
      {STEP_LABEL.map((l, i) => (
        <div key={l} className={i < cur || status === 'diambil' ? 'done' : i === cur ? 'cur' : ''}><i>{i < cur || status === 'diambil' ? '✓' : ''}</i>{l}</div>
      ))}
    </div>
  );
}

export function OrderCard({ o }: { o: Order }) {
  const d = useData();
  const app = useApp();
  const paid = d.orderPaid(o.id);
  const sisa = o.total - paid;
  const cu = d.customer.get(o.customer_id);
  const next = NEXT_STATUS[o.status];
  const closed = o.status === 'diambil' || o.status === 'batal';

  const advance = () => {
    if (next === 'diambil' && sisa > 0) return app.sheet(<PaySheet o={o} thenTake />);
    void app.run(() => setOrderStatus(o.id, next!), 'Status: ' + STATUS[next!][0]);
  };

  return (
    <div className="card">
      <div className="row"><b>{cu?.name || '-'}</b><span className="sp" /><span className={'tag ' + STATUS[o.status][1]}>{STATUS[o.status][0]}</span></div>
      <div className="mut">{o.order_no} · ambil {tgl(dayOf(o.pickup_at))}, {jam(o.pickup_at)}</div>
      {o.status !== 'batal' && <Track status={o.status} />}
      <div className="row" style={{ margin: '10px 0', gap: 8 }}>
        {d.orderItems(o.id).map(i => {
          const v = d.variant.get(i.variant_id);
          return <span key={i.id} className="row" style={{ gap: 6, background: 'var(--bg)', borderRadius: 14, padding: '4px 10px 4px 4px' }}><Thumb color={v?.color || '#f0567e'} small /><span><b>{i.qty}</b> {v?.name}</span></span>;
        })}
      </div>
      <div className="row mut">
        <span>Total <b style={{ color: 'var(--ink)' }}>{rp(o.total)}</b></span>
        <span>Dibayar {rp(paid)}</span>
        {sisa > 0 ? <span className="tag red">Sisa {rp(sisa)}</span> : <span className="tag ok">Lunas</span>}
      </div>
      {!closed && (
        <div className="row" style={{ marginTop: 10 }}>
          {next && <button className="btn sm" onClick={advance}>{next === 'diambil' ? 'Tandai diambil' : 'Jadikan ' + STATUS[next][0].toLowerCase()}</button>}
          {sisa > 0 && <button className="btn sm sec" onClick={() => app.sheet(<PaySheet o={o} />)}>Terima bayar</button>}
          <button className="btn sm ghost" onClick={() => app.sheet(<WaSheet o={o} />)}>Pengingat WA</button>
          <button className="btn sm ghost" onClick={() => app.sheet(<CancelSheet o={o} />)}>Batal</button>
        </div>
      )}
    </div>
  );
}

function PaySheet({ o, thenTake }: { o: Order; thenTake?: boolean }) {
  const d = useData();
  const app = useApp();
  const sisa = o.total - d.orderPaid(o.id);
  const [amount, setAmount] = useState(sisa);
  const [method, setMethod] = useState<PayMethod>('tunai');
  async function save() {
    const r = await app.run(() => payOrder(o.id, amount, method), thenTake ? undefined : 'Pembayaran dicatat');
    if (!r.ok) return;
    if (thenTake && amount >= sisa) {
      const r2 = await app.run(() => setOrderStatus(o.id, 'diambil'), 'Lunas dan diambil');
      if (!r2.ok) return;
    }
    app.close();
  }
  return (
    <>
      <h2>Terima pembayaran</h2>
      <p className="mut">{o.order_no} · {d.customer.get(o.customer_id)?.name}</p>
      <div className="kpi hero"><span>Sisa tagihan</span><b>{rp(sisa)}</b></div>
      <label className="f" htmlFor="pa">Jumlah diterima</label>
      <MoneyInput id="pa" value={amount} onChange={setAmount} />
      <label className="f" htmlFor="pm">Metode</label>
      <select className="i" id="pm" value={method} onChange={e => setMethod(e.target.value as PayMethod)}>
        <option value="tunai">Tunai</option><option value="qris">QRIS</option><option value="transfer">Transfer</option>
      </select>
      {thenTake && <p className="note" style={{ marginTop: 8 }}>Pesanan harus lunas sebelum diambil.</p>}
      <div style={{ height: 14 }} />
      <Cta onClick={save}>{thenTake ? 'Lunasi dan tandai diambil' : 'Simpan pembayaran'}</Cta>
    </>
  );
}

function WaSheet({ o }: { o: Order }) {
  const d = useData();
  const app = useApp();
  const cu = d.customer.get(o.customer_id);
  const sisa = o.total - d.orderPaid(o.id);
  const msg = `Halo ${cu?.name}, kami dari ${d.settings.store_name} mengingatkan pesanan ${o.order_no}: ${d.orderItems(o.id).map(i => i.qty + ' ' + d.variant.get(i.variant_id)?.name).join(', ')}. Jadwal ambil ${tgl(dayOf(o.pickup_at))} pukul ${jam(o.pickup_at)}.${sisa > 0 ? ' Sisa pembayaran ' + rp(sisa) + '.' : ''} Terima kasih!`;
  const phone = waNumber(cu?.phone || '');
  return (
    <>
      <h2>Pengingat WhatsApp</h2>
      <p className="mut">Ke {cu?.name} · {cu?.phone || 'nomor belum diisi'}</p>
      <div className="receipt" style={{ fontFamily: 'inherit' }}>{msg}</div>
      <div style={{ height: 12 }} />
      <a className="btn full" style={{ display: 'grid', placeItems: 'center', textDecoration: 'none' }}
        href={`https://wa.me/${phone}?text=${encodeURIComponent(msg)}`} target="_blank" rel="noopener noreferrer">Buka WhatsApp</a>
      <div style={{ height: 8 }} />
      <button className="btn sec full" onClick={() => navigator.clipboard?.writeText(msg).then(() => app.toast('Tersalin'), () => app.toast('Tidak bisa menyalin'))}>Salin pesan</button>
    </>
  );
}

function CancelSheet({ o }: { o: Order }) {
  const d = useData();
  const app = useApp();
  const paid = d.orderPaid(o.id);
  return (
    <>
      <h2>Batalkan {o.order_no}?</h2>
      <p>Stok yang dicadangkan akan dilepas.{paid > 0 && ` DP ${rp(paid)} perlu dikembalikan atau dicatat sesuai kesepakatan.`}</p>
      <button className="btn full" onClick={async () => { if ((await app.run(() => setOrderStatus(o.id, 'batal'), 'Pesanan dibatalkan')).ok) app.close(); }}>Ya, batalkan pesanan</button>
    </>
  );
}

function NewOrder() {
  const d = useData();
  const app = useApp();
  const [cid, setCid] = useState(d.customers[0]?.id || '');
  const [newCust, setNewCust] = useState({ name: '', phone: '' });
  const [date, setDate] = useState(addDays(today(), 1));
  const [time, setTime] = useState('07:00');
  const [qty, setQty] = useState<Record<string, number>>({});
  const [dp, setDp] = useState(0);
  const [dpm, setDpm] = useState<PayMethod>('tunai');
  const cust = d.customer.get(cid);
  const total = d.activeVariants.reduce((a, v) => a + (qty[v.id] || 0) * d.priceFor(v, cust), 0);

  async function save() {
    let customer_id = cid;
    if (cid === '__new') {
      const r = await app.run(() => saveCustomer({ name: newCust.name, phone: newCust.phone, is_wholesale: false, is_member: true }));
      if (!r.ok || !r.value) return;
      customer_id = r.value.id;
    }
    const r = await app.run(() => createOrder({
      customer_id, pickup_at: localIso(date, time), dp, dp_method: dpm, created_by: app.user.id,
      items: Object.entries(qty).map(([variant_id, q]) => ({ variant_id, qty: q }))
    }), 'Pesanan disimpan');
    if (r.ok) app.close();
  }

  const T = today();
  const people = [...d.customers].sort((a, b) => a.name.localeCompare(b.name));
  const count = Object.values(qty).reduce((a, q) => a + q, 0);
  const sisa = Math.max(0, total - dp);
  const days: [string, string][] = [[T, 'Hari ini'], [addDays(T, 1), 'Besok'], [addDays(T, 2), 'Lusa']];
  const pd = new Date(date + 'T00:00:00');

  return (
    <>
      <h2>Pesanan baru</h2>

      <div className="sec"><i>1</i>Untuk siapa?</div>
      <div className="people">
        <button type="button" className={cid === '__new' ? 'on' : ''} onClick={() => setCid('__new')}><span className="av sm new">+</span>Baru</button>
        {people.map(c => (
          <button type="button" key={c.id} className={cid === c.id ? 'on' : ''} onClick={() => setCid(c.id)} aria-pressed={cid === c.id}>
            <span className="av sm" style={{ '--c': tint(c.name) } as CSSProperties}>{c.name.slice(0, 1).toUpperCase()}</span>
            {c.name.split(' ').slice(0, 2).join(' ')}
          </button>
        ))}
      </div>
      {cid === '__new' ? (
        <div className="row">
          <div style={{ flex: 1 }}><label className="f" htmlFor="ncn">Nama</label><input className="i" id="ncn" value={newCust.name} onChange={e => setNewCust({ ...newCust, name: e.target.value })} /></div>
          <div style={{ flex: 1 }}><label className="f" htmlFor="ncp">Nomor HP</label><input className="i" id="ncp" inputMode="tel" value={newCust.phone} onChange={e => setNewCust({ ...newCust, phone: e.target.value })} /></div>
        </div>
      ) : cust && (
        <p className="note" style={{ margin: '2px 0 0' }}>{cust.phone || 'Tanpa nomor HP'}{cust.is_wholesale && <> · <span className="tag">Harga grosir</span></>}</p>
      )}

      <div className="sec"><i>2</i>Kapan diambil?</div>
      <div className="when">
        <div className="cal"><small>{pd.toLocaleDateString('id-ID', { month: 'short' })}</small><b>{pd.getDate()}</b><small>{pd.toLocaleDateString('id-ID', { weekday: 'short' })}</small></div>
        <div className="sp">
          <Chips value={days.some(([k]) => k === date) ? date : ''} onChange={setDate} options={days} />
          <div className="row" style={{ flexWrap: 'nowrap' }}>
            <input className="i" type="date" id="od" aria-label="Tanggal ambil" value={date} min={T} onChange={e => setDate(e.target.value)} />
            <input className="i" type="time" id="ot" aria-label="Jam ambil" value={time} onChange={e => setTime(e.target.value)} style={{ width: 112, flex: 'none' }} />
          </div>
        </div>
      </div>

      <div className="sec"><i>3</i>Bakpao apa saja? {count > 0 && <span className="tag">{count} pcs</span>}</div>
      <div className="card list">
        {d.activeVariants.map(v => {
          const q = qty[v.id] || 0;
          return (
            <div className={'it' + (q ? ' picked' : '')} key={v.id}>
              <Thumb color={v.color} small />
              <span className="sp"><b>{v.name}</b><br /><span className="price" style={{ fontSize: 14 }}>{rp(d.priceFor(v, cust))}</span>{q > 0 && <><br /><span className="mut" style={{ fontSize: 13 }}>Subtotal {rp(q * d.priceFor(v, cust))}</span></>}</span>
              <Stepper label={v.name} value={q} step={5} onChange={n => setQty({ ...qty, [v.id]: n })} />
            </div>
          );
        })}
      </div>
      <p className="note" style={{ marginTop: -4 }}>Tombol +/− menambah 5. Ketuk angka untuk mengetik jumlah lain.</p>

      <div className="sec"><i>4</i>Uang muka (DP)</div>
      <Chips value={dp === 0 ? '0' : dp === Math.round(total / 2) ? '50' : dp === total ? '100' : ''} onChange={k => setDp(k === '0' ? 0 : k === '50' ? Math.round(total / 2) : total)}
        options={[['0', 'Tanpa DP'], ['50', 'DP 50%'], ['100', 'Lunas']]} />
      <label className="f" htmlFor="odp" style={{ marginTop: 0 }}>Jumlah DP (Rp)</label>
      <MoneyInput id="odp" value={dp} onChange={setDp} />
      {dp > 0 && (
        <div className="opt" role="radiogroup" style={{ marginTop: 10 }}>
          {(['tunai', 'qris', 'transfer'] as PayMethod[]).map(m => (
            <button key={m} type="button" role="radio" aria-checked={dpm === m} className={dpm === m ? 'on' : ''} onClick={() => setDpm(m)}>{METHOD_LABEL[m]}</button>
          ))}
        </div>
      )}

      <h3>Ringkasan</h3>
      <div className="card summary">
        <div className="r"><span>{count} bakpao</span><span className="v num">{rp(total)}</span></div>
        <div className="r"><span>DP{dp > 0 ? ` (${METHOD_LABEL[dpm]})` : ''}</span><span className="v num">− {rp(dp)}</span></div>
        <div className="r total"><span>Sisa dibayar saat ambil</span><span className="num">{rp(sisa)}</span></div>
        <div className="r" style={{ fontSize: 13 }}><span>Diambil</span><span className="v">{tgl(date)}, {time.replace(':', '.')}</span></div>
      </div>
      <Cta onClick={save} disabled={!count}>Simpan pesanan · {rp(total)}</Cta>
    </>
  );
}

export function Pesanan() {
  const d = useData();
  const app = useApp();
  const [f, setF] = useState<'aktif' | 'hari' | 'selesai'>('aktif');
  const T = today();
  const list = d.orders
    .filter(o => f === 'aktif' ? !['diambil', 'batal'].includes(o.status) : f === 'hari' ? dayOf(o.pickup_at) === T : ['diambil', 'batal'].includes(o.status))
    .sort((a, b) => f === 'selesai' ? b.pickup_at.localeCompare(a.pickup_at) : a.pickup_at.localeCompare(b.pickup_at))
    .slice(0, 100);
  return (
    <>
      <Cta onClick={() => app.sheet(<NewOrder />)}>Pesanan baru</Cta>
      <div style={{ height: 12 }} />
      <Chips value={f} onChange={setF} options={[['aktif', 'Aktif'], ['hari', 'Ambil hari ini'], ['selesai', 'Selesai & batal']]} />
      {list.length ? list.map(o => <OrderCard key={o.id} o={o} />) : <div className="card"><Empty>Tidak ada pesanan.</Empty></div>}
      <p className="note">Stok untuk pesanan aktif dicadangkan, dan baru berkurang saat pesanan ditandai diambil.</p>
    </>
  );
}
