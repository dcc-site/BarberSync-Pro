import { useEffect, useState, type CSSProperties } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { saveSettings, saveUser, saveVariant, setPin } from '../actions';
import { downloadBackup, restoreBackup } from '../backup';
import { db, type Role, type User, type Variant } from '../db';
import { useData } from '../data';
import { deviceCode, setDeviceCode } from '../repo';
import { connectDevice, connectedEmail, disconnectDevice, getServerConfig, getStatus, setServerConfig, subscribeStatus, syncNow } from '../sync';
import { rp } from '../util';
import { Bun, Cta, MoneyInput, Seg, Thumb, tint, useApp } from '../ui';

export function Pengaturan() {
  const d = useData();
  const app = useApp();
  const st = d.settings;
  return (
    <>
      <div className="store">
        <i className="dot" style={{ width: 110, height: 110, right: -30, top: -36 }} />
        <span className="logo"><Bun color="#ff5f8a" steam /></span>
        <span className="sp">
          <b>{st.store_name}</b>
          <span>{[st.address, st.phone].filter(Boolean).join(' · ') || 'Alamat dan nomor HP belum diisi'}</span>
          <em title="Biaya gas & listrik per adonan">Gas+listrik {rp(st.overhead_per_batch)}</em>
        </span>
        <button className="btn sm" onClick={() => app.sheet(<ProfileEdit />)}>Ubah</button>
      </div>

      <h3>Varian dan harga <button className="more" onClick={() => app.sheet(<VariantEdit />)}>+ Tambah</button></h3>
      <div className="card list">
        {d.variants.map(v => (
          <button className="it ing" key={v.id} onClick={() => app.sheet(<VariantEdit v={v} />)} style={{ alignItems: 'center' }}>
            <Thumb small color={v.color} />
            <span className="sp"><b>{v.name}</b><br /><span className="mut">Ecer <b className="price">{rp(v.price)}</b> · grosir {rp(v.wholesale_price)}</span></span>
            {!v.active && <span className="tag">Nonaktif</span>}
            <span className="chev" aria-hidden="true" />
          </button>
        ))}
      </div>

      <h3>Pengguna <button className="more" onClick={() => app.sheet(<UserEdit />)}>+ Tambah</button></h3>
      <div className="card list">
        {d.users.map(u => (
          <div className="it" key={u.id}>
            <span className="av sm" style={{ '--c': tint(u.name) } as CSSProperties}>{u.name.slice(0, 1).toUpperCase()}</span>
            <span className="sp"><b>{u.name}</b>{u.id === app.user.id && <span className="mut"> (Anda)</span>}<br />
              <span className={'tag ' + (u.role === 'pemilik' ? '' : 'ok')}>{u.role === 'pemilik' ? 'Pemilik' : 'Penjual'}</span>{!u.active && <> <span className="tag red">Nonaktif</span></>}</span>
            <button className="btn sm sec" onClick={() => app.sheet(<PinEdit u={u} />)}>PIN</button>
            <button className="btn sm ghost" onClick={() => app.sheet(<UserEdit u={u} />)}>Ubah</button>
          </div>
        ))}
      </div>

      <Server />
      <Backup />
    </>
  );
}

function ProfileEdit() {
  const d = useData();
  const app = useApp();
  const [f, setF] = useState({ store_name: d.settings.store_name, address: d.settings.address, phone: d.settings.phone, overhead_per_batch: d.settings.overhead_per_batch });
  async function save() {
    if ((await app.run(() => saveSettings(f), 'Profil toko disimpan')).ok) app.close();
  }
  return (
    <>
      <h2>Profil toko</h2>
      <label className="f" htmlFor="sn">Nama toko</label><input className="i" id="sn" value={f.store_name} onChange={e => setF({ ...f, store_name: e.target.value })} />
      <label className="f" htmlFor="sa">Alamat</label><input className="i" id="sa" value={f.address} onChange={e => setF({ ...f, address: e.target.value })} />
      <label className="f" htmlFor="sh">Nomor HP</label><input className="i" id="sh" inputMode="tel" value={f.phone} onChange={e => setF({ ...f, phone: e.target.value })} />
      <label className="f" htmlFor="so">Biaya gas & listrik per adonan (untuk HPP)</label><MoneyInput id="so" value={f.overhead_per_batch} onChange={n => setF({ ...f, overhead_per_batch: n })} />
      <div style={{ height: 16 }} />
      <Cta onClick={save}>Simpan profil</Cta>
    </>
  );
}

const COLORS = ['#e2a65c', '#6b3e26', '#7a9a3a', '#f2c230', '#9b2c2c', '#d9cbb5', '#c8102e', '#3b6ea5', '#8e5aa8'];

function VariantEdit({ v }: { v?: Variant }) {
  const d = useData();
  const app = useApp();
  const [f, setF] = useState({ name: v?.name || '', price: v?.price || 0, wholesale_price: v?.wholesale_price || 0, color: v?.color || COLORS[0], active: v?.active ?? true });
  async function save() {
    const r = await app.run(() => saveVariant({ id: v?.id, ...f }), 'Varian disimpan');
    if (r.ok) app.close();
  }
  return (
    <>
      <div className="profile"><Thumb color={f.color} /></div>
      <h2>{v ? 'Ubah ' + v.name : 'Varian baru'}</h2>
      <label className="f" htmlFor="vn">Nama varian</label><input className="i" id="vn" value={f.name} onChange={e => setF({ ...f, name: e.target.value })} />
      <div className="row">
        <div style={{ flex: 1 }}><label className="f" htmlFor="vp">Harga ecer</label><MoneyInput id="vp" value={f.price} onChange={price => setF({ ...f, price })} /></div>
        <div style={{ flex: 1 }}><label className="f" htmlFor="vg">Harga grosir</label><MoneyInput id="vg" value={f.wholesale_price} onChange={wholesale_price => setF({ ...f, wholesale_price })} /></div>
      </div>
      <label className="f">Warna cap</label>
      <div className="swatches">{COLORS.map(c => <button key={c} type="button" aria-label={'Warna ' + c} aria-pressed={f.color === c} className={f.color === c ? 'on' : ''} onClick={() => setF({ ...f, color: c })} style={{ background: c }} />)}</div>
      {v && <p className="note" style={{ marginTop: 8 }}>HPP saat ini {rp(d.hpp(v.id))}. Resep diatur di Produksi → Resep.</p>}
      <label className="cb"><input type="checkbox" checked={f.active} onChange={e => setF({ ...f, active: e.target.checked })} /> Tampil di kasir</label>
      <div style={{ height: 14 }} />
      <Cta onClick={save}>Simpan varian</Cta>
    </>
  );
}

function PinEdit({ u }: { u: User }) {
  const app = useApp();
  const [p, setP] = useState('');
  return (
    <>
      <h2>PIN {u.name}</h2>
      <label className="f" htmlFor="np">PIN baru (4 angka)</label>
      <input className="i" id="np" inputMode="numeric" maxLength={4} value={p} onChange={e => setP(e.target.value.replace(/\D/g, ''))} autoFocus />
      <div style={{ height: 14 }} />
      <Cta onClick={async () => { if ((await app.run(() => setPin(u.id, p), 'PIN diganti')).ok) app.close(); }}>Simpan PIN</Cta>
    </>
  );
}

function UserEdit({ u }: { u?: User }) {
  const app = useApp();
  const [f, setF] = useState({ name: u?.name || '', role: (u?.role || 'penjual') as Role, pin: '', active: u?.active ?? true });
  async function save() {
    const r = await app.run(() => saveUser({ id: u?.id, ...f, pin: f.pin || undefined }), 'Pengguna disimpan');
    if (r.ok) app.close();
  }
  return (
    <>
      <h2>{u ? 'Ubah pengguna' : 'Pengguna baru'}</h2>
      <label className="f" htmlFor="un">Nama</label><input className="i" id="un" value={f.name} onChange={e => setF({ ...f, name: e.target.value })} />
      <label className="f">Peran</label>
      <Seg value={f.role} onChange={role => setF({ ...f, role })} options={[['penjual', 'Penjual'], ['pemilik', 'Pemilik']] as [Role, string][]} style={{ marginBottom: 0 }} />
      {!u && <><label className="f" htmlFor="up">PIN (4 angka)</label><input className="i" id="up" inputMode="numeric" maxLength={4} value={f.pin} onChange={e => setF({ ...f, pin: e.target.value.replace(/\D/g, '') })} /></>}
      {u && u.id !== app.user.id && <label className="cb"><input type="checkbox" checked={f.active} onChange={e => setF({ ...f, active: e.target.checked })} /> Aktif (bisa masuk)</label>}
      <div style={{ height: 14 }} />
      <Cta onClick={save}>Simpan</Cta>
    </>
  );
}

function Server() {
  const app = useApp();
  const [st, setSt] = useState(getStatus());
  const [email, setEmail] = useState<string | undefined>();
  const [f, setF] = useState({ url: '', key: '', email: '', password: '' });
  const [code, setCode] = useState('');
  const [busy, setBusy] = useState(false);
  useEffect(() => subscribeStatus(setSt), []);
  useEffect(() => {
    void connectedEmail().then(setEmail);
    void getServerConfig().then(c => c && setF(x => ({ ...x, url: c.url, key: c.key })));
    void deviceCode().then(setCode);
  }, [st.connected]);
  const lastSync = useLiveQuery(() => db.meta.get('last_sync'))?.value as string | undefined;

  async function connect() {
    setBusy(true);
    await app.run(async () => {
      if (!f.url || !f.key || !f.email || !f.password) throw new Error('Lengkapi semua isian');
      await setServerConfig({ url: f.url.trim(), key: f.key.trim() });
      await connectDevice(f.email.trim(), f.password);
      if (getStatus().error) throw new Error(getStatus().error!);
    }, 'Perangkat terhubung dan tersinkron');
    setBusy(false);
  }

  return (
    <>
      <h3>Perangkat dan sinkron</h3>
      <div className="card">
        <div className={'state ' + (st.connected ? (st.error ? 'red' : 'ok') : '')} style={{ margin: '0 0 6px' }}>
          <span className="ic">{st.connected ? (st.error ? '!' : '✓') : '•'}</span>
          <span className="sp"><b>{st.connected ? (st.error ? 'Gagal sinkron' : 'Terhubung ke server') : 'Belum terhubung'}</b>
            <span>{st.connected ? `${st.queue} perubahan antre · sinkron terakhir ${lastSync ? new Date(lastSync).toLocaleString('id-ID') : '–'}` : 'Data tetap aman di perangkat ini.'}</span></span>
        </div>
        <label className="f" htmlFor="dc">Kode perangkat (awalan nomor transaksi)</label>
        <div className="row">
          <input className="i" id="dc" style={{ flex: 1 }} value={code} onChange={e => setCode(e.target.value.toUpperCase())} maxLength={6} />
          <button className="btn sec" onClick={() => void app.run(async () => { await setDeviceCode(code); setCode(await deviceCode()); }, 'Kode perangkat disimpan')}>Simpan</button>
        </div>
        <p className="note" style={{ marginTop: 6 }}>Bila memakai lebih dari satu HP, beri kode berbeda (HP1, HP2) agar nomor transaksi tidak bentrok.</p>
        {st.connected ? (
          <>
            <p style={{ margin: '14px 0 8px' }}>Masuk sebagai <b>{email}</b></p>
            {st.error && <p className="err">Gagal sinkron: {st.error}</p>}
            <div className="row">
              <button className="btn" style={{ flex: 1 }} disabled={st.syncing} onClick={() => void syncNow()}>{st.syncing ? 'Menyinkron…' : 'Sinkron sekarang'}</button>
              {app.user.role === 'pemilik' && <button className="btn ghost" onClick={() => void app.run(disconnectDevice, 'Perangkat diputus dari server')}>Putuskan</button>}
            </div>
          </>
        ) : app.user.role === 'pemilik' ? (
          <>
            <p className="mut">Data akan dikirim ke server setelah perangkat terhubung.</p>
            <label className="f" htmlFor="su">Alamat server (Supabase URL)</label><input className="i" id="su" value={f.url} onChange={e => setF({ ...f, url: e.target.value })} placeholder="https://xxxx.supabase.co" />
            <label className="f" htmlFor="sk">Kunci publik (anon key)</label><input className="i" id="sk" value={f.key} onChange={e => setF({ ...f, key: e.target.value })} />
            <label className="f" htmlFor="se">Email pemilik</label><input className="i" id="se" type="email" autoComplete="username" value={f.email} onChange={e => setF({ ...f, email: e.target.value })} />
            <label className="f" htmlFor="sp">Kata sandi</label><input className="i" id="sp" type="password" autoComplete="current-password" value={f.password} onChange={e => setF({ ...f, password: e.target.value })} />
            <div style={{ height: 12 }} />
            <Cta disabled={busy} onClick={connect}>{busy ? 'Menghubungkan…' : 'Hubungkan perangkat'}</Cta>
          </>
        ) : <p className="mut">Minta pemilik menghubungkan perangkat ini.</p>}
      </div>
    </>
  );
}

function Backup() {
  const app = useApp();
  const lastBackup = useLiveQuery(() => db.meta.get('last_backup'))?.value as string | undefined;
  async function restore(file: File) {
    if (!confirm('Data di perangkat ini akan diganti isi backup. Lanjutkan?')) return;
    const r = await app.run(async () => restoreBackup(await file.text()), 'Data dipulihkan');
    if (r.ok) setTimeout(() => location.reload(), 800);
  }
  return (
    <>
      <h3>Backup dan pemulihan</h3>
      <div className="promo col">
        <b>Backup terakhir: {lastBackup ? new Date(lastBackup).toLocaleString('id-ID') : 'belum pernah'}</b>
        <span>Unduh salinan seluruh data (file .json), lalu simpan ke Google Drive atau kirim ke WhatsApp sendiri. Data juga disalin ke server saat tersinkron.</span>
        <div className="row" style={{ marginTop: 12 }}>
          <button className="btn" style={{ flex: 1 }} onClick={() => void app.run(downloadBackup, 'File backup diunduh')}>Buat backup</button>
          <label className="btn sec" style={{ flex: 1, display: 'grid', placeItems: 'center', cursor: 'pointer' }}>
            Pulihkan
            <input type="file" accept="application/json,.json" style={{ display: 'none' }} onChange={e => { const file = e.target.files?.[0]; e.target.value = ''; if (file) void restore(file); }} />
          </label>
        </div>
      </div>
    </>
  );
}
