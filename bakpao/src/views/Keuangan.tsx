import { useState, type CSSProperties } from 'react';
import { addExpense, saveCashClosing } from '../actions';
import type { PayMethod } from '../db';
import { useData } from '../data';
import { addDays, rp, sum, tgl, today } from '../util';
import { can, Check, Chips, Cta, Empty, Hero, METHOD_LABEL, MoneyInput, tint, useApp } from '../ui';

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
  const month = T.slice(0, 8) + '01';
  const mexp = d.expenses.filter(e => e.expense_date >= month && e.expense_date <= T);
  const byCat = [...new Set(mexp.map(e => e.category))].map(c => [c, sum(mexp.filter(e => e.category === c), e => e.amount)] as const).sort((a, b) => b[1] - a[1]);
  const mtot = sum(mexp, e => e.amount);
  return (
    <>
      <Hero label={<>Masuk tunai hari ini · {tgl(T)}</>} value={rp(s.cash)} art={['#7a9a3a', '#ffa07a']}
        meta={[`Non-tunai ${rp(s.nonCash)}`, `Keluar ${rp(s.expenses)}`]} />
      {closed ? (
        <div className="state ok">
          <span className="ic"><Check /></span>
          <span className="sp"><b>Kas hari ini sudah ditutup</b><span>Selisih {closed.difference >= 0 ? '+' : ''}{rp(closed.difference)} · oleh {d.user.get(closed.closed_by)?.name || '-'}</span></span>
        </div>
      ) : (
        <div className="state">
          <span className="ic">!</span>
          <span className="sp"><b>Kas hari ini belum ditutup</b><span>Hitung uang di laci di akhir hari.</span></span>
        </div>
      )}
      {closed
        ? <button className="btn sec full" onClick={() => app.sheet(<CashClose />)}>Tutup kas ulang</button>
        : <Cta onClick={() => app.sheet(<CashClose />)}>Tutup kas hari ini</Cta>}
      {owner && (
        <>
          <h3>Pengeluaran bulan ini <span className="tag">{rp(mtot)}</span></h3>
          {byCat.length > 0 && (
            <div className="card">
              <div className="stack">{byCat.map(([c, v]) => <i key={c} style={{ flex: v, background: tint(c) }} title={c} />)}</div>
              <div className="legend">{byCat.map(([c, v]) => <span key={c}><i style={{ background: tint(c) }} />{c} <b>{rp(v)}</b></span>)}</div>
            </div>
          )}
          <button className="btn full" onClick={() => app.sheet(<ExpNew />)}>+ Catat pengeluaran</button>
          <div style={{ height: 12 }} />
          <div className="card list">
            {exps.map(e => (
              <div className="it" key={e.id}>
                <span className="av sm" style={{ '--c': tint(e.category) } as CSSProperties}>{e.category.slice(0, 1)}</span>
                <span className="sp"><b>{e.category}</b><br /><span className="mut">{tgl(e.expense_date)} · {METHOD_LABEL[e.method as PayMethod] || e.method}{e.note && e.note !== '-' ? ` · ${e.note}` : ''}</span></span>
                <span className="num"><b>− {rp(e.amount)}</b></span>
              </div>
            ))}
            {!exps.length && <Empty>Belum ada.</Empty>}
          </div>
        </>
      )}
      <h3>Riwayat tutup kas</h3>
      <div className="card list">
        {closings.map(c => {
          const ok = Math.abs(c.difference) < 1;
          return (
            <div className="it" key={c.id}>
              <span className={'dotc ' + (ok ? 'ok' : 'red')} />
              <span className="sp"><b>{tgl(c.closing_date)}</b><br /><span className="mut">fisik {rp(c.actual_cash)} · seharusnya {rp(c.expected_cash)}</span></span>
              <span className={'tag ' + (ok ? 'ok' : 'red')}>{ok ? 'Pas' : (c.difference >= 0 ? '+' : '') + rp(c.difference)}</span>
            </div>
          );
        })}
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
      <div className="card summary" style={{ marginTop: 12 }}>
        <div className="r"><span>Kas awal</span><span className="v num">{rp(opening)}</span></div>
        <div className="r"><span>Penjualan & pesanan tunai</span><span className="v num">+ {rp(cashIn)}</span></div>
        <div className="r"><span>Pengeluaran tunai</span><span className="v num">− {rp(cashExpenses)}</span></div>
        <div className="r total"><span>Kas seharusnya</span><span className="num">{rp(expected)}</span></div>
      </div>
      <label className="f" htmlFor="kf">Uang fisik di laci</label>
      <MoneyInput id="kf" value={actual} onChange={setActual} placeholder="Hitung uang di laci" />
      <div className={'diff ' + (!actual ? '' : Math.abs(diff) < 1 ? 'ok' : 'red')}>
        <span>Selisih</span>
        <b>{actual ? (diff >= 0 ? '+' : '') + rp(diff) : '–'}</b>
        <small>{!actual ? 'Isi uang fisik untuk melihat selisih' : Math.abs(diff) < 1 ? 'Kas pas' : diff > 0 ? 'Uang lebih dari seharusnya' : 'Uang kurang dari seharusnya'}</small>
      </div>
      <Cta onClick={save}>Tutup kas</Cta>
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
      <label className="f">Kategori</label>
      <Chips value={cat} onChange={setCat} options={EXPENSE_CATEGORIES.map(c => [c, c] as [string, string])} wrap />
      {cat === 'Bahan' && <p className="note" style={{ marginTop: 6 }}>Untuk bahan baku, lebih baik catat lewat Stok → Catat pembelian agar stok bahan ikut bertambah.</p>}
      <label className="f" htmlFor="ea">Jumlah (Rp)</label><MoneyInput id="ea" value={amount} onChange={setAmount} />
      <div className="row">
        <div style={{ flex: 1 }}><label className="f" htmlFor="em">Dibayar dengan</label>
          <select className="i" id="em" value={method} onChange={e => setMethod(e.target.value as PayMethod)}><option value="tunai">Tunai dari laci</option><option value="transfer">Transfer</option><option value="qris">QRIS</option></select></div>
        <div style={{ flex: 1 }}><label className="f" htmlFor="ed">Tanggal</label><input className="i" type="date" id="ed" value={date} max={today()} onChange={e => setDate(e.target.value)} /></div>
      </div>
      <label className="f" htmlFor="en">Catatan</label><input className="i" id="en" value={note} onChange={e => setNote(e.target.value)} />
      <div style={{ height: 14 }} />
      <Cta onClick={save}>Simpan · {rp(amount)}</Cta>
    </>
  );
}
