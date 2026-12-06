import { useState } from 'react';
import { addExpense, saveCashClosing } from '../actions';
import type { PayMethod } from '../db';
import { useData } from '../data';
import { addDays, rp, tgl, today } from '../util';
import { can, Empty, MoneyInput, useApp } from '../ui';

export const EXPENSE_CATEGORIES = ['Bahan', 'Gas', 'Listrik', 'Sewa', 'Gaji', 'Kemasan', 'Lain-lain'];

export function Keuangan() {
  const d = useData();
  const app = useApp();
  const T = today();
  const s = d.summary(T, T);
  const closed = d.cash_closings.find(c => c.closing_date === T);
  const owner = can(app.user.role, 'pengeluaran');
  const exps = [...d.expenses].sort((a, b) => b.expense_date.localeCompare(a.expense_date) || b.created_at.localeCompare(a.created_at)).slice(0, 10);
  const closings = [...d.cash_closings].sort((a, b) => b.closing_date.localeCompare(a.closing_date)).slice(0, 14);
  return (
    <>
      <div className="kpis">
        <div className="kpi hero"><span>Masuk tunai hari ini</span><b>{rp(s.cash)}</b></div>
        <div className="kpi"><span>Non-tunai</span><b>{rp(s.nonCash)}</b></div>
        <div className="kpi"><span>Pengeluaran</span><b>{rp(s.expenses)}</b></div>
      </div>
      {closed && (
        <div className="card" style={{ background: 'var(--okS)', borderColor: 'transparent' }}>
          <b>Kas hari ini sudah ditutup.</b><br />
          <span className="mut">Selisih {closed.difference >= 0 ? '+' : ''}{rp(closed.difference)} oleh {d.user.get(closed.closed_by)?.name || '-'}</span>
        </div>
      )}
      <button className={'btn full ' + (closed ? 'sec' : '')} onClick={() => app.sheet(<CashClose />)}>{closed ? 'Tutup kas ulang' : 'Tutup kas hari ini'}</button>
      {owner && (
        <>
          <h3>Pengeluaran</h3>
          <button className="btn sec full" onClick={() => app.sheet(<ExpNew />)}>+ Catat pengeluaran</button>
          <div style={{ height: 10 }} />
          <div className="card list">
            {exps.map(e => (
              <div className="it" key={e.id}>
                <span className="sp"><b>{e.category}</b> <span className="mut">{tgl(e.expense_date)} · {e.method}</span><br /><span className="mut">{e.note}</span></span>
                <span className="num">{rp(e.amount)}</span>
              </div>
            ))}
            {!exps.length && <Empty>Belum ada.</Empty>}
          </div>
        </>
      )}
      <h3>Riwayat tutup kas</h3>
      <div className="card list">
        {closings.map(c => (
          <div className="it" key={c.id}>
            <span className="sp">{tgl(c.closing_date)}<br /><span className="mut">seharusnya {rp(c.expected_cash)}</span></span>
            <span className="num">{rp(c.actual_cash)}</span>
            <span className={'tag ' + (Math.abs(c.difference) < 1 ? 'ok' : 'red')}>{c.difference >= 0 ? '+' : ''}{rp(c.difference)}</span>
          </div>
        ))}
        {!closings.length && <Empty>Belum ada.</Empty>}
      </div>
    </>
  );
}

function CashClose() {
  const d = useData();
  const app = useApp();
  const T = today();
  const prev = [...d.cash_closings].filter(c => c.closing_date < T).sort((a, b) => b.closing_date.localeCompare(a.closing_date))[0];
  const existing = d.cash_closings.find(c => c.closing_date === T);
  const [opening, setOpening] = useState(existing?.opening_cash ?? (prev?.closing_date === addDays(T, -1) ? prev.opening_cash : 200000));
  const [actual, setActual] = useState(existing?.actual_cash ?? 0);
  const { cashIn, cashExpenses, expected } = d.expectedCash(T, opening);
  const diff = actual - expected;
  async function save() {
    if (!actual) return app.toast('Isi uang fisik di laci');
    const r = await app.run(() => saveCashClosing({ closing_date: T, opening_cash: opening, cash_in: cashIn, cash_expenses: cashExpenses, expected_cash: expected, actual_cash: actual, difference: diff, closed_by: app.user.id }), 'Kas ditutup');
    if (r.ok) app.close();
  }
  return (
    <>
      <h2>Tutup kas hari ini</h2>
      <label className="f" htmlFor="ka">Kas awal (modal kembalian)</label>
      <MoneyInput id="ka" value={opening} onChange={setOpening} />
      <div className="card list" style={{ marginTop: 12 }}>
        <div className="it"><span className="sp">Penjualan & pembayaran pesanan tunai</span><span className="num">{rp(cashIn)}</span></div>
        <div className="it"><span className="sp">Pengeluaran tunai</span><span className="num">− {rp(cashExpenses)}</span></div>
        <div className="it"><b className="sp">Kas seharusnya</b><b className="num">{rp(expected)}</b></div>
      </div>
      <label className="f" htmlFor="kf">Uang fisik di laci</label>
      <MoneyInput id="kf" value={actual} onChange={setActual} placeholder="Hitung uang di laci" />
      <p className="row" style={{ fontSize: 18 }}>
        <span className="sp">Selisih</span>
        <b className="num" style={{ color: !actual ? undefined : Math.abs(diff) < 1 ? 'var(--ok)' : 'var(--red)' }}>{actual ? (diff >= 0 ? '+' : '') + rp(diff) : '–'}</b>
      </p>
      <button className="btn full" onClick={save}>Tutup kas</button>
    </>
  );
}

function ExpNew() {
  const app = useApp();
  const [cat, setCat] = useState('Gas');
  const [amount, setAmount] = useState(0);
  const [method, setMethod] = useState<PayMethod>('tunai');
  const [note, setNote] = useState('');
  const [date, setDate] = useState(today());
  async function save() {
    const r = await app.run(() => addExpense({ category: cat, amount, method, note, created_by: app.user.id, date }), 'Pengeluaran dicatat');
    if (r.ok) app.close();
  }
  return (
    <>
      <h2>Catat pengeluaran</h2>
      <label className="f" htmlFor="ec">Kategori</label>
      <select className="i" id="ec" value={cat} onChange={e => setCat(e.target.value)}>{EXPENSE_CATEGORIES.map(c => <option key={c}>{c}</option>)}</select>
      {cat === 'Bahan' && <p className="note" style={{ marginTop: 6 }}>Untuk bahan baku, lebih baik catat lewat Stok → Catat pembelian agar stok bahan ikut bertambah.</p>}
      <label className="f" htmlFor="ea">Jumlah (Rp)</label><MoneyInput id="ea" value={amount} onChange={setAmount} />
      <div className="row">
        <div style={{ flex: 1 }}><label className="f" htmlFor="em">Dibayar dengan</label>
          <select className="i" id="em" value={method} onChange={e => setMethod(e.target.value as PayMethod)}><option value="tunai">Tunai dari laci</option><option value="transfer">Transfer</option><option value="qris">QRIS</option></select></div>
        <div style={{ flex: 1 }}><label className="f" htmlFor="ed">Tanggal</label><input className="i" type="date" id="ed" value={date} max={today()} onChange={e => setDate(e.target.value)} /></div>
      </div>
      <label className="f" htmlFor="en">Catatan</label><input className="i" id="en" value={note} onChange={e => setNote(e.target.value)} />
      <div style={{ height: 14 }} />
      <button className="btn full" onClick={save}>Simpan</button>
    </>
  );
}
