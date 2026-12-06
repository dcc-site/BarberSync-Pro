import { useState } from 'react';
import { recordProduction, savePlan, saveRecipe } from '../actions';
import { useData } from '../data';
import { addDays, dayOf, fmtQ, num, rp, tgl, today } from '../util';
import { Empty, Seg, Stepper, useApp } from '../ui';

export function Produksi() {
  const [t, setT] = useState<'rencana' | 'hpp' | 'resep'>('rencana');
  return (
    <>
      <Seg value={t} onChange={setT} options={[['rencana', 'Rencana'], ['hpp', 'HPP'], ['resep', 'Resep']]} />
      {t === 'rencana' ? <Rencana /> : t === 'hpp' ? <Hpp /> : <Resep />}
    </>
  );
}

function Rencana() {
  const d = useData();
  const app = useApp();
  const T = today();
  const plan: Record<string, number> = {};
  for (const p of d.production_plans) if (p.plan_date === T) plan[p.variant_id] = p.planned_qty;
  const need = d.needFor(plan);
  const short = [...need].filter(([k, n]) => n > d.ingredientStock(k));
  const ordNeed = (vid: string) => d.orders
    .filter(o => ['dipesan', 'diproduksi'].includes(o.status) && dayOf(o.pickup_at) <= addDays(T, 1))
    .reduce((a, o) => a + d.orderItems(o.id).filter(i => i.variant_id === vid).reduce((x, i) => x + i.qty, 0), 0);
  const any = Object.values(plan).some(q => q > 0);
  const log = d.productions.filter(p => p.production_date === T).sort((a, b) => b.created_at.localeCompare(a.created_at));

  return (
    <>
      <p className="note">Isi jumlah bakpao yang akan dibuat hari ini. Tombol +/− per adonan.</p>
      <div className="card list">
        {d.activeVariants.map(v => {
          const y = d.recipeOf.get(v.id)?.batch_yield || 0;
          const on = ordNeed(v.id);
          return (
            <div className="it" key={v.id}>
              <span className="sp"><b>{v.name}</b><br /><span className="mut">Stok {d.stock(v.id)}{on ? ` · pesanan ${on}` : ''}{y ? ` · ${y}/adonan` : ' · resep belum ada'}</span></span>
              <Stepper label={'Rencana ' + v.name} value={plan[v.id] || 0} step={y || 1}
                onChange={n => void app.run(() => savePlan(T, v.id, n, app.user.id))} />
            </div>
          );
        })}
      </div>
      <h3>Kebutuhan bahan</h3>
      <div className="card list">
        {need.size ? [...need].map(([k, n]) => {
          const i = d.ingredient.get(k);
          const st = d.ingredientStock(k);
          const bad = n > st;
          return (
            <div className="it" key={k}>
              <span className="sp">{i?.name}</span>
              <span className={'num ' + (bad ? '' : 'mut')} style={bad ? { color: 'var(--red)', fontWeight: 700 } : undefined}>{fmtQ(n)} / {fmtQ(st)} {i?.unit}</span>
              {bad && <span className="tag red">Kurang</span>}
            </div>
          );
        }) : <Empty>Isi rencana untuk melihat kebutuhan bahan.</Empty>}
      </div>
      {short.length > 0 && <p className="note" style={{ color: 'var(--red)' }}>{short.length} bahan kurang. Catat pembelian dulu di menu Stok.</p>}
      <button className="btn full" disabled={!any} onClick={() => app.sheet(<RecordSheet plan={plan} />)}>Catat hasil produksi</button>
      <h3>Produksi hari ini</h3>
      <div className="card list">
        {log.map(p => (
          <div className="it" key={p.id}>
            <span className="sp">{d.variant.get(p.variant_id)?.name} <span className="mut">{p.batches} adonan</span></span>
            <span className="num">{p.produced_qty} jadi{p.failed_qty ? ` · ${p.failed_qty} gagal` : ''}</span>
          </div>
        ))}
        {!log.length && <Empty>Belum ada produksi tercatat hari ini.</Empty>}
      </div>
    </>
  );
}

function RecordSheet({ plan }: { plan: Record<string, number> }) {
  const d = useData();
  const app = useApp();
  const vs = d.activeVariants.filter(v => plan[v.id] > 0);
  const [rows, setRows] = useState(() => Object.fromEntries(vs.map(v => [v.id, { jadi: String(plan[v.id]), gagal: '0' }])));
  async function save() {
    const r = await app.run(() => recordProduction(vs.map(v => ({
      variant_id: v.id, planned_qty: plan[v.id], produced_qty: Math.max(0, Math.round(num(rows[v.id].jadi))), failed_qty: Math.max(0, Math.round(num(rows[v.id].gagal)))
    })), app.user.id), 'Produksi dicatat, stok diperbarui');
    if (r.ok) app.close();
  }
  return (
    <>
      <h2>Catat hasil produksi</h2>
      <p className="mut">Bahan berkurang sesuai resep (dibulatkan ke atas per adonan). Stok bakpao bertambah sesuai jumlah jadi.</p>
      <div className="list">
        {vs.map(v => {
          const y = d.recipeOf.get(v.id)?.batch_yield || 1;
          return (
            <div className="it" style={{ display: 'block' }} key={v.id}>
              <b>{v.name}</b> <span className="mut">{Math.ceil(plan[v.id] / y)} adonan · rencana {plan[v.id]}</span>
              <div className="row">
                <div style={{ flex: 1 }}><label className="f" htmlFor={'pj-' + v.id}>Jadi</label><input className="i" id={'pj-' + v.id} inputMode="numeric" value={rows[v.id].jadi} onChange={e => setRows({ ...rows, [v.id]: { ...rows[v.id], jadi: e.target.value } })} /></div>
                <div style={{ flex: 1 }}><label className="f" htmlFor={'pg-' + v.id}>Gagal / rusak</label><input className="i" id={'pg-' + v.id} inputMode="numeric" value={rows[v.id].gagal} onChange={e => setRows({ ...rows, [v.id]: { ...rows[v.id], gagal: e.target.value } })} /></div>
              </div>
            </div>
          );
        })}
      </div>
      <div style={{ height: 14 }} />
      <button className="btn full" onClick={save}>Simpan hasil</button>
    </>
  );
}

function Hpp() {
  const d = useData();
  return (
    <>
      <p className="note">HPP = (biaya bahan per adonan + gas & listrik {rp(d.settings.overhead_per_batch)} per adonan) ÷ hasil per adonan. Harga bahan memakai harga beli terakhir.</p>
      <div className="card list">
        {d.variants.map(v => {
          const h = d.hpp(v.id);
          const m = v.price ? ((v.price - h) / v.price) * 100 : 0;
          return (
            <div className="it" key={v.id}>
              <span className="sp"><b>{v.name}</b><br /><span className="mut">Jual {rp(v.price)} · grosir {rp(v.wholesale_price)}</span></span>
              <span className="num"><b>{h ? rp(h) : '–'}</b><br />{h > 0 && <span className={'tag ' + (m < 35 ? 'warn' : 'ok')}>Margin {Math.round(m)}%</span>}</span>
            </div>
          );
        })}
      </div>
      <ProduksiRiwayat />
    </>
  );
}

function ProduksiRiwayat() {
  const d = useData();
  const from = addDays(today(), -13);
  const rows = d.productions.filter(p => p.production_date >= from).sort((a, b) => b.created_at.localeCompare(a.created_at)).slice(0, 30);
  return (
    <>
      <h3>Riwayat produksi 14 hari</h3>
      <div className="card list">
        {rows.map(p => (
          <div className="it" key={p.id}>
            <span className="sp">{d.variant.get(p.variant_id)?.name} <span className="mut">{tgl(p.production_date)} · {p.batches} adonan</span></span>
            <span className="num">{p.produced_qty} jadi{p.failed_qty ? ` · ${p.failed_qty} gagal` : ''}</span>
          </div>
        ))}
        {!rows.length && <Empty>Belum ada.</Empty>}
      </div>
    </>
  );
}

function Resep() {
  const d = useData();
  const app = useApp();
  return (
    <>
      {d.variants.map(v => {
        const r = d.recipeOf.get(v.id);
        const items = r ? d.recipeItems.get(r.id) || [] : [];
        return (
          <details className="card" key={v.id}>
            <summary>{v.name} <span className="mut">· {r ? `${r.batch_yield} bakpao per adonan` : 'belum ada resep'}</span></summary>
            <div className="list" style={{ marginTop: 6 }}>
              {items.map(it => <div className="it" key={it.id}><span className="sp">{d.ingredient.get(it.ingredient_id)?.name}</span><span className="num">{fmtQ(it.qty_per_batch)} {d.ingredient.get(it.ingredient_id)?.unit}</span></div>)}
            </div>
            <button className="btn sm sec" style={{ marginTop: 8 }} onClick={() => app.sheet(<RecipeEdit vid={v.id} />)}>Ubah resep</button>
          </details>
        );
      })}
      {!d.variants.length && <div className="card"><Empty>Belum ada varian.</Empty></div>}
    </>
  );
}

function RecipeEdit({ vid }: { vid: string }) {
  const d = useData();
  const app = useApp();
  const r = d.recipeOf.get(vid);
  const [y, setY] = useState(String(r?.batch_yield || 30));
  const cur = new Map((r ? d.recipeItems.get(r.id) || [] : []).map(i => [i.ingredient_id, i.qty_per_batch]));
  const [q, setQ] = useState<Record<string, string>>(() => Object.fromEntries(d.ingredients.map(i => [i.id, cur.has(i.id) ? String(cur.get(i.id)).replace('.', ',') : ''])));
  async function save() {
    const res = await app.run(() => saveRecipe(vid, Math.round(num(y)), d.ingredients.map(i => ({ ingredient_id: i.id, qty_per_batch: num(q[i.id]) }))), 'Resep disimpan');
    if (res.ok) app.close();
  }
  return (
    <>
      <h2>Resep {d.variant.get(vid)?.name}</h2>
      <label className="f" htmlFor="ry">Hasil per adonan (bakpao)</label>
      <input className="i" id="ry" inputMode="numeric" value={y} onChange={e => setY(e.target.value)} />
      <label className="f">Takaran per adonan (kosongkan bila tidak dipakai)</label>
      <div className="list">
        {d.ingredients.map(i => (
          <div className="it" key={i.id}>
            <span className="sp">{i.name}</span>
            <input className="i num" style={{ width: 100 }} inputMode="decimal" value={q[i.id]} onChange={e => setQ({ ...q, [i.id]: e.target.value })} aria-label={'Takaran ' + i.name} />
            <span className="mut" style={{ width: 44 }}>{i.unit}</span>
          </div>
        ))}
      </div>
      <div style={{ height: 14 }} />
      <button className="btn full" onClick={save}>Simpan resep</button>
    </>
  );
}
