import { useState } from 'react';
import { useData } from '../data';
import { addDays, dayOf, download, fmtQ, jam, pad2, rp, sum, tgl, today } from '../util';
import { buildXlsx, type Sheet } from '../xlsx';
import { Chips, Empty, Hero, Thumb, useApp } from '../ui';

type Period = 'hari' | 'minggu' | 'bulan' | 'custom';

export function Laporan() {
  const d = useData();
  const app = useApp();
  const T = today();
  const [p, setP] = useState<Period>('minggu');
  const [range, setRange] = useState({ from: addDays(T, -6), to: T });
  const from = p === 'hari' ? T : p === 'minggu' ? addDays(T, -6) : p === 'bulan' ? T.slice(0, 8) + '01' : range.from;
  const to = p === 'custom' ? range.to : T;
  const s = d.summary(from, to);
  const vs = d.variants.map(v => [v, s.byVariant.get(v.id) || 0] as const).filter(([v, q]) => v.active || q).sort((a, b) => b[1] - a[1]);
  const mx = vs[0]?.[1] || 1;
  const hours = s.byHour.slice(6, 22);
  const hmx = Math.max(...hours) || 1;
  const pk = s.byHour.indexOf(Math.max(...s.byHour));
  const days: string[] = [];
  for (let x = from; x <= to && days.length < 400; x = addDays(x, 1)) days.push(x);
  const opn = d.stock_opnames.filter(o => o.opname_date >= from && o.opname_date <= to).sort((a, b) => b.opname_date.localeCompare(a.opname_date));
  const discarded = d.variant_movements.filter(m => m.reason === 'buang' && dayOf(m.occurred_at) >= from && dayOf(m.occurred_at) <= to);
  const failed = d.productions.filter(x => x.production_date >= from && x.production_date <= to);
  const label = from === to ? tgl(from) : `${tgl(from)} – ${tgl(to)}`;

  function exportXlsx() {
    const sheets: Sheet[] = [
      { name: 'Ringkasan', rows: [['Periode', label], ['Penjualan kasir', s.omzet], ['Pembayaran pesanan', s.orderIn], ['Total pemasukan', s.revenue], ['HPP', Math.round(s.cogs)], ['Laba kasar', Math.round(s.gross)], ['Pengeluaran operasional (selain Bahan)', s.opex], ['Pengeluaran Bahan', s.expenses - s.opex], ['Laba bersih', Math.round(s.net)], ['Jumlah transaksi', s.count], ['Tunai', s.cash], ['QRIS', s.qris], ['Transfer', s.transfer]] },
      { name: 'Harian', rows: [['Tanggal', 'Transaksi', 'Penjualan kasir', 'Pembayaran pesanan', 'Pemasukan', 'Tunai', 'Non-tunai', 'Pengeluaran', 'Laba bersih', 'Kas fisik', 'Selisih kas'],
        ...days.map(day => { const x = d.summary(day, day); const cc = d.cash_closings.find(c => c.closing_date === day); return [day, x.count, x.omzet, x.orderIn, x.revenue, x.cash, x.nonCash, x.expenses, Math.round(x.net), cc?.actual_cash ?? null, cc?.difference ?? null]; })] },
      { name: 'Transaksi', rows: [['No', 'Waktu', 'Pelanggan', 'Item', 'Subtotal', 'Diskon', 'Total', 'Metode', 'Status'],
        ...d.transactions.filter(t => dayOf(t.transaction_at) >= from && dayOf(t.transaction_at) <= to).sort((a, b) => a.transaction_at.localeCompare(b.transaction_at)).map(t => [
          t.transaction_no, new Date(t.transaction_at).toLocaleString('id-ID'), t.customer_id ? d.customer.get(t.customer_id)?.name : '',
          d.txItems(t.id).map(i => `${i.qty} ${d.variant.get(i.variant_id)?.name}`).join(', '), t.subtotal, t.discount, t.total, d.txPays(t.id).map(x => x.method).join(','), t.status])] },
      { name: 'Varian', rows: [['Varian', 'Terjual (pcs)', 'Penjualan kasir (Rp)', 'HPP/pcs', 'Stok fisik', 'Dicadangkan'], ...vs.map(([v, q]) => [v.name, q, s.byVariantRp.get(v.id) || 0, Math.round(d.hpp(v.id)), d.stock(v.id), d.reserved(v.id)])] },
      { name: 'Jam ramai', rows: [['Jam', 'Penjualan (Rp)'], ...s.byHour.map((v, h) => [pad2(h) + '.00', v])] },
      { name: 'Pengeluaran', rows: [['Tanggal', 'Kategori', 'Jumlah', 'Metode', 'Catatan'], ...d.expenses.filter(e => e.expense_date >= from && e.expense_date <= to).sort((a, b) => a.expense_date.localeCompare(b.expense_date)).map(e => [e.expense_date, e.category, e.amount, e.method, e.note])] },
      { name: 'Stok bahan', rows: [['Bahan', 'Satuan', 'Stok', 'Minimum', 'Harga terakhir'], ...d.ingredients.map(i => [i.name, i.unit, Math.round(d.ingredientStock(i.id) * 1000) / 1000, i.min_stock, i.last_purchase_price])] },
      { name: 'Opname', rows: [['Tanggal', 'Bahan', 'Sistem', 'Fisik', 'Selisih'], ...opn.map(o => [o.opname_date, d.ingredient.get(o.ingredient_id)?.name, o.system_qty, o.physical_qty, o.difference])] }
    ];
    download(`laporan-bakpao-${from}_${to}.xlsx`, buildXlsx(sheets) as BlobPart, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
    app.toast('File Excel diunduh');
  }

  return (
    <>
      <div className="noprint">
        <Chips value={p} onChange={setP} options={[['hari', 'Hari ini'], ['minggu', '7 hari'], ['bulan', 'Bulan ini'], ['custom', 'Pilih tanggal']]} />
        {p === 'custom' && (
          <div className="row" style={{ marginBottom: 12 }}>
            <input className="i" type="date" style={{ flex: 1 }} value={range.from} max={range.to} onChange={e => setRange({ ...range, from: e.target.value })} aria-label="Dari" />
            <input className="i" type="date" style={{ flex: 1 }} value={range.to} min={range.from} max={T} onChange={e => setRange({ ...range, to: e.target.value })} aria-label="Sampai" />
          </div>
        )}
      </div>
      <Hero tone="berry" label={<>Laba bersih · {label}</>} value={rp(s.net)} art={['#6fa8dc', '#ffc94d']}
        meta={[`${s.count} transaksi`, `Laba kasar ${rp(s.gross)}`]} />
      <div className="kpis">
        <div className="kpi"><span>Pemasukan</span><b>{rp(s.revenue)}</b></div>
        <div className="kpi"><span>Bakpao terjual</span><b>{sum([...s.byVariant.values()], q => q)} pcs</b></div>
        <div className="kpi"><span>Pengeluaran</span><b>{rp(s.expenses)}</b></div>
        <div className="kpi"><span>Rata-rata belanja</span><b>{rp(s.count ? s.omzet / s.count : 0)}</b></div>
      </div>
      <h3>Rincian</h3>
      <div className="card summary">
        <div className="r"><span>Penjualan kasir</span><span className="v num">{rp(s.omzet)}</span></div>
        <div className="r"><span>Pembayaran pesanan (DP & pelunasan)</span><span className="v num">{rp(s.orderIn)}</span></div>
        <div className="r"><span>HPP bakpao terjual</span><span className="v num">− {rp(s.cogs)}</span></div>
        <div className="r"><span>Pengeluaran operasional</span><span className="v num">− {rp(s.opex)}</span></div>
        <div className="r total"><span>Laba bersih</span><span className="num">{rp(s.net)}</span></div>
        <div className="r" style={{ fontSize: 13 }}><span>Belanja bahan (sudah lewat HPP)</span><span className="num">{rp(s.expenses - s.opex)}</span></div>
      </div>
      <div className="pays">
        <div><span>Tunai</span><b>{rp(s.cash)}</b></div>
        <div><span>QRIS</span><b>{rp(s.qris)}</b></div>
        <div><span>Transfer</span><b>{rp(s.transfer)}</b></div>
      </div>
      {days.length > 1 && days.length <= 31 && (
        <>
          <h3>Per hari</h3>
          <div className="card">
            <table className="t">
              <thead><tr><th>Tanggal</th><th className="num">Pemasukan</th><th className="num">Kas</th></tr></thead>
              <tbody>
                {days.slice().reverse().map(day => {
                  const cc = d.cash_closings.find(c => c.closing_date === day);
                  return <tr key={day}><td>{tgl(day)}</td><td className="num">{rp(s.byDay.get(day) || 0)}</td><td className="num">{cc ? <span className={'tag ' + (Math.abs(cc.difference) < 1 ? 'ok' : 'red')}>{cc.difference >= 0 ? '+' : ''}{rp(cc.difference)}</span> : <span className="mut">–</span>}</td></tr>;
                })}
              </tbody>
            </table>
          </div>
        </>
      )}
      <h3>Varian terlaris</h3>
      <div className="card list rank">
        {vs.map(([v, q], i) => (
          <div className="it" key={v.id}>
            <span className={'n' + (i < 3 ? ' top' : '')}>{i + 1}</span>
            <Thumb small color={v.color} />
            <span className="sp">
              <span className="row"><b className="sp">{v.name}</b><span className="num"><b>{q}</b> pcs</span></span>
              <span className="bar thin"><i style={{ width: (q / mx) * 100 + '%' }} /></span>
              {vs.length > 2 && i >= vs.length - 2 && <span className="tag warn">Paling sepi</span>}
            </span>
          </div>
        ))}
        {!vs.length && <Empty>Belum ada data.</Empty>}
      </div>
      <h3>Jam ramai</h3>
      <div className="card">
        <p style={{ margin: 0 }}>{s.count ? <>Paling ramai sekitar <b className="price">pukul {pad2(pk)}.00</b></> : <span className="mut">Belum ada transaksi.</span>}</p>
        <div className="hours">{hours.map((v, i) => <div key={i} className={i + 6 === pk ? 'pk' : ''} style={{ height: Math.max(2, (v / hmx) * 100) + '%' }} title={`${pad2(i + 6)}.00 · ${rp(v)}`} />)}</div>
        <div className="hlab"><span>06</span><span>10</span><span>14</span><span>18</span><span>21</span></div>
      </div>
      <h3>Stok bakpao</h3>
      <div className="card list">
        {d.activeVariants.map(v => <div className="it" key={v.id}><Thumb small color={v.color} /><span className="sp"><b>{v.name}</b><br /><span className="mut">fisik {d.stock(v.id)}</span></span><span className="num"><b className="big">{d.available(v.id)}</b><br /><span className="mut">tersedia</span></span></div>)}
        <div className="it"><span className="sp mut">Dibuang periode ini</span><span className="num">{-sum(discarded, m => m.qty)} pcs</span></div>
        <div className="it"><span className="sp mut">Gagal produksi periode ini</span><span className="num">{sum(failed, x => x.failed_qty)} pcs</span></div>
      </div>
      <h3>Selisih stok opname</h3>
      <div className="card list">
        {opn.map(o => {
          const i = d.ingredient.get(o.ingredient_id);
          return <div className="it" key={o.id}><span className="sp">{i?.name} <span className="mut">{tgl(o.opname_date)}</span></span><span className="num" style={o.difference < 0 ? { color: 'var(--red)' } : undefined}>{o.difference > 0 ? '+' : ''}{fmtQ(o.difference)} {i?.unit}</span></div>;
        })}
        {!opn.length && <Empty>Tidak ada opname di periode ini.</Empty>}
      </div>
      <TxList from={from} to={to} />
      <div className="row noprint">
        <button className="btn" style={{ flex: 1 }} onClick={exportXlsx}>Ekspor Excel</button>
        <button className="btn sec" style={{ flex: 1 }} onClick={() => window.print()}>Ekspor PDF</button>
      </div>
      <p className="note noprint" style={{ marginTop: 8 }}>Ekspor PDF membuka dialog cetak; pilih "Simpan sebagai PDF".</p>
    </>
  );
}

function TxList({ from, to }: { from: string; to: string }) {
  const d = useData();
  const rows = d.transactions.filter(t => t.status === 'dibatalkan' && dayOf(t.transaction_at) >= from && dayOf(t.transaction_at) <= to);
  if (!rows.length) return null;
  return (
    <>
      <h3>Transaksi dibatalkan</h3>
      <div className="card list">
        {rows.map(t => <div className="it" key={t.id}><span className="sp">{t.transaction_no} <span className="mut">{tgl(dayOf(t.transaction_at))} {jam(t.transaction_at)} · {t.cancel_reason || '-'}</span></span><span className="num">{rp(t.total)}</span></div>)}
      </div>
    </>
  );
}
