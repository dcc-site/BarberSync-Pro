import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { alive, db, type User } from './db';
import { DataProvider, useData } from './data';
import { setupStore } from './seed';
import { connectDevice, getServerConfig, getStatus, setServerConfig, subscribeStatus, syncNow, type SyncStatus } from './sync';
import { hashPin } from './util';
import { AppContext, allowedTab, Bun, Cta, Drip, errorText, Icon, LogoutIcon, NAV, Sheet, TITLE, Toast, type Tab } from './ui';
import { Beranda } from './views/Beranda';
import { Kasir } from './views/Kasir';
import { Pesanan } from './views/Pesanan';
import { Produksi } from './views/Produksi';
import { Stok } from './views/Stok';
import { Pelanggan } from './views/Pelanggan';
import { Keuangan } from './views/Keuangan';
import { Laporan } from './views/Laporan';
import { Lainnya } from './views/Lainnya';
import { Pengaturan } from './views/Pengaturan';

export function useToast() {
  const [msg, setMsg] = useState<string | null>(null);
  useEffect(() => {
    if (!msg) return;
    const t = setTimeout(() => setMsg(null), 2600);
    return () => clearTimeout(t);
  }, [msg]);
  return [msg, setMsg] as const;
}

export function App() {
  const users = useLiveQuery(async () => alive(await db.users.toArray()));
  const [userId, setUserId] = useState<string | null>(() => sessionStorage.getItem('bakpao-user'));
  if (!users) return null;
  if (!users.length) return <Setup />;
  const user = users.find(u => u.id === userId && u.active);
  if (!user) return <Login users={users.filter(u => u.active)} onLogin={u => { sessionStorage.setItem('bakpao-user', u.id); setUserId(u.id); }} />;
  return (
    <DataProvider>
      <Shell user={user} logout={() => { sessionStorage.removeItem('bakpao-user'); setUserId(null); }} />
    </DataProvider>
  );
}

/* ---------- Penyiapan pertama ---------- */
function Setup() {
  const [mode, setMode] = useState<'baru' | 'hubung'>('baru');
  const [f, setF] = useState({ store_name: '', owner_name: '', owner_pin: '', seller_name: '', seller_pin: '', demo: true });
  const [srv, setSrv] = useState({ url: '', key: '', email: '', password: '' });
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState(false);
  useEffect(() => { void getServerConfig().then(c => c && setSrv(s => ({ ...s, url: c.url, key: c.key }))); }, []);
  const set = (k: keyof typeof f) => (e: React.ChangeEvent<HTMLInputElement>) => setF({ ...f, [k]: e.target.type === 'checkbox' ? e.target.checked : e.target.value });

  async function create() {
    setErr('');
    if (!f.store_name.trim() || !f.owner_name.trim()) return setErr('Isi nama toko dan nama pemilik');
    if (!/^\d{4}$/.test(f.owner_pin)) return setErr('PIN pemilik harus 4 angka');
    if (f.seller_name && !/^\d{4}$/.test(f.seller_pin)) return setErr('PIN penjual harus 4 angka');
    setBusy(true);
    try { await setupStore({ ...f, seller_name: f.seller_name.trim() || undefined, seller_pin: f.seller_name.trim() ? f.seller_pin : undefined }); }
    catch (e) { setErr(errorText(e)); }
    finally { setBusy(false); }
  }
  async function connect() {
    setErr('');
    if (!srv.url || !srv.key || !srv.email || !srv.password) return setErr('Lengkapi semua isian');
    setBusy(true);
    try {
      await setServerConfig({ url: srv.url.trim(), key: srv.key.trim() });
      await connectDevice(srv.email.trim(), srv.password);
      const st = getStatus();
      if (st.error) throw new Error(st.error);
      if (!(await db.users.count())) setErr('Terhubung, tetapi server belum berisi data toko. Pilih "Toko baru" untuk mulai; data akan dikirim ke server.');
    } catch (e) { setErr(errorText(e)); }
    finally { setBusy(false); }
  }

  return (
    <div className="app">
      <div className="login" style={{ minHeight: 'auto', paddingBottom: 26 }}>
        <Drip />
        <div className="row" style={{ alignItems: 'flex-end' }}>
          <div className="sp">
            <h1 style={{ fontSize: 'clamp(34px,10vw,46px)' }}>Selamat datang</h1>
            <p style={{ margin: 0, opacity: 0.92 }}>Siapkan aplikasi kasir bakpao di perangkat ini.</p>
          </div>
          <span style={{ width: 96, height: 82, flex: 'none' }}><Bun color="#ff5f8a" steam /></span>
        </div>
      </div>
      <main style={{ paddingBottom: 40 }}>
        <div className="seg">
          <button className={mode === 'baru' ? 'on' : ''} onClick={() => setMode('baru')}>Toko baru</button>
          <button className={mode === 'hubung' ? 'on' : ''} onClick={() => setMode('hubung')}>Hubungkan ke server</button>
        </div>
        {mode === 'baru' ? (
          <div className="card">
            <label className="f" htmlFor="sn">Nama toko</label><input className="i" id="sn" value={f.store_name} onChange={set('store_name')} placeholder="Bakpao Kukus Mekar" />
            <label className="f" htmlFor="on">Nama pemilik</label><input className="i" id="on" value={f.owner_name} onChange={set('owner_name')} />
            <label className="f" htmlFor="op">PIN pemilik (4 angka)</label><input className="i" id="op" inputMode="numeric" maxLength={4} value={f.owner_pin} onChange={set('owner_pin')} />
            <label className="f" htmlFor="pn">Nama penjual (boleh dikosongkan)</label><input className="i" id="pn" value={f.seller_name} onChange={set('seller_name')} />
            {f.seller_name && <><label className="f" htmlFor="pp">PIN penjual (4 angka)</label><input className="i" id="pp" inputMode="numeric" maxLength={4} value={f.seller_pin} onChange={set('seller_pin')} /></>}
            <label className="cb"><input type="checkbox" checked={f.demo} onChange={set('demo')} /> Isi dengan data contoh (varian, bahan, resep, transaksi 7 hari)</label>
            {err && <p className="err">{err}</p>}
            <div style={{ height: 10 }} />
            <Cta disabled={busy} onClick={create}>{busy ? 'Menyiapkan…' : 'Mulai'}</Cta>
          </div>
        ) : (
          <div className="card">
            <p className="mut" style={{ marginTop: 0 }}>Untuk perangkat kedua atau setelah ganti HP. Data toko diunduh dari server.</p>
            <label className="f" htmlFor="su">Alamat server (Supabase URL)</label><input className="i" id="su" value={srv.url} onChange={e => setSrv({ ...srv, url: e.target.value })} placeholder="https://xxxx.supabase.co" />
            <label className="f" htmlFor="sk">Kunci publik (anon key)</label><input className="i" id="sk" value={srv.key} onChange={e => setSrv({ ...srv, key: e.target.value })} />
            <label className="f" htmlFor="se">Email pemilik</label><input className="i" id="se" type="email" autoComplete="username" value={srv.email} onChange={e => setSrv({ ...srv, email: e.target.value })} />
            <label className="f" htmlFor="sp">Kata sandi</label><input className="i" id="sp" type="password" autoComplete="current-password" value={srv.password} onChange={e => setSrv({ ...srv, password: e.target.value })} />
            {err && <p className="err">{err}</p>}
            <div style={{ height: 10 }} />
            <Cta disabled={busy} onClick={connect}>{busy ? 'Menghubungkan…' : 'Hubungkan dan unduh data'}</Cta>
          </div>
        )}
      </main>
    </div>
  );
}

/* ---------- Login PIN ---------- */
function Login({ users, onLogin }: { users: User[]; onLogin: (u: User) => void }) {
  const store = useLiveQuery(() => db.settings.toCollection().first());
  const [pick, setPick] = useState(users[0]?.id);
  const [buf, setBuf] = useState('');
  const [msg, setMsg] = useToast();
  const u = users.find(x => x.id === pick) ?? users[0];

  const bufRef = useRef('');
  const press = useCallback(async (k: string) => {
    // Pakai ref agar ketukan cepat beruntun tidak memakai nilai lama.
    const next = k === '⌫' ? bufRef.current.slice(0, -1) : (bufRef.current + k).slice(0, 4);
    bufRef.current = next;
    setBuf(next);
    if (k !== '⌫' && next.length === 4) {
      const ok = (await hashPin(u.id, next)) === u.pin_hash;
      bufRef.current = '';
      setBuf('');
      if (ok) onLogin(u);
      else setMsg('PIN salah, coba lagi');
    }
  }, [u, onLogin, setMsg]);

  useEffect(() => {
    const h = (e: KeyboardEvent) => {
      if (/^\d$/.test(e.key)) void press(e.key);
      else if (e.key === 'Backspace') void press('⌫');
    };
    window.addEventListener('keydown', h);
    return () => window.removeEventListener('keydown', h);
  }, [press]);

  return (
    <div className="app">
      <div className="login">
        <Drip />
        <div style={{ textAlign: 'center' }}>
          <span style={{ display: 'inline-block', width: 84, height: 72 }}><Bun color="#ff5f8a" steam /></span>
          <h1>{store?.store_name || 'Toko Bakpao'}</h1>
          <p style={{ margin: 0, opacity: 0.92 }}>Pilih pengguna, lalu masukkan PIN.</p>
        </div>
        <div className="who">
          {users.map(x => (
            <button key={x.id} className={x.id === u.id ? 'on' : ''} onClick={() => { setPick(x.id); setBuf(''); bufRef.current = ''; }}>
              <span className="av">{x.name[0]}</span>
              <span><b>{x.name}</b><br /><small>{x.role === 'pemilik' ? 'Pemilik' : 'Penjual'}</small></span>
            </button>
          ))}
        </div>
        <div className="dots" aria-label={`${buf.length} dari 4 angka`}>{[0, 1, 2, 3].map(i => <i key={i} className={i < buf.length ? 'f' : ''} />)}</div>
        <div className="pad">
          {['1', '2', '3', '4', '5', '6', '7', '8', '9', '', '0', '⌫'].map((k, i) => k === '' ? <span key={i} /> : (
            <button key={i} onClick={() => void press(k)} aria-label={k === '⌫' ? 'Hapus' : k}>{k}</button>
          ))}
        </div>
        <p style={{ textAlign: 'center', opacity: 0.9, fontSize: 14, margin: '16px 0 0' }}>Masuk sebagai <b>{u.name}</b></p>
        <p className="tagline">Hangat di setiap gigitan</p>
      </div>
      <Toast msg={msg} />
    </div>
  );
}

/* ---------- Kerangka setelah login ---------- */
function useSyncStatus() {
  const [s, setS] = useState<SyncStatus>(getStatus());
  useEffect(() => subscribeStatus(setS), []);
  return s;
}

function SyncPill() {
  const s = useSyncStatus();
  const ok = s.connected && s.online && !s.error && s.queue === 0;
  const label = s.syncing ? 'Menyinkron…'
    : ok ? 'Tersinkron'
    : !s.connected ? `Lokal · ${s.queue}`
    : s.online && s.error ? `Gagal · ${s.queue}`
    : `Offline · ${s.queue}`;
  const full = s.syncing || ok ? label : `${!s.connected ? 'Belum terhubung' : s.online && s.error ? 'Gagal sinkron' : 'Offline'} · ${s.queue} perubahan antre`;
  return (
    <button className={'pill ' + (ok ? '' : 'off')} onClick={() => void syncNow()} title={[full, s.error || (s.connected ? 'Ketuk untuk sinkron sekarang' : 'Hubungkan ke server di Pengaturan')].join('\n')} aria-label={full}>
      <i />{label}
    </button>
  );
}

const VIEWS: Record<Tab, () => ReactNode> = {
  beranda: Beranda, kasir: Kasir, pesanan: Pesanan, produksi: Produksi, lainnya: Lainnya,
  stok: Stok, pelanggan: Pelanggan, keuangan: Keuangan, laporan: Laporan, pengaturan: Pengaturan
};

function Shell({ user, logout }: { user: User; logout: () => void }) {
  const d = useData();
  const [tab, setTab] = useState<Tab>(user.role === 'pemilik' ? 'beranda' : 'kasir');
  const [sheet, setSheet] = useState<ReactNode>(null);
  const [msg, setMsg] = useToast();
  const close = useCallback(() => setSheet(null), []);
  const ctx = useMemo(() => ({
    user, tab, logout,
    go: (t: Tab) => { if (allowedTab(user.role, t)) { setTab(t); setSheet(null); window.scrollTo(0, 0); } },
    sheet: (c: ReactNode) => setSheet(c),
    close,
    toast: (m: string) => setMsg(m),
    run: async <T,>(f: () => Promise<T>, ok?: string) => {
      try { const value = await f(); if (ok) setMsg(ok); return { ok: true, value }; }
      catch (e) { setMsg(errorText(e)); return { ok: false }; }
    }
  }), [user, tab, logout, close, setMsg]);
  const View = VIEWS[allowedTab(user.role, tab) ? tab : 'kasir'];
  const parent = user.role === 'pemilik' && ['stok', 'pelanggan', 'keuangan', 'laporan', 'pengaturan'].includes(tab) ? 'lainnya' : tab;

  return (
    <AppContext.Provider value={ctx}>
      <div className="app">
        <header className="top">
          <span className="brand"><Bun color="#ff5f8a" /></span>
          <div style={{ flex: 1 }}><h1>{TITLE[tab]}</h1><small>{d.settings.store_name} · {user.name}</small></div>
          <SyncPill />
          <button className="iconbtn" onClick={logout} aria-label="Keluar" title="Keluar"><LogoutIcon /></button>
        </header>
        <main><View /></main>
        <nav className="nav">
          {NAV[user.role].map(([k, l, i]) => (
            <button key={k} className={parent === k ? 'on' : ''} onClick={() => ctx.go(k)} aria-current={parent === k ? 'page' : undefined}><Icon name={i} />{l}</button>
          ))}
        </nav>
      </div>
      {sheet && <Sheet onClose={close}>{sheet}</Sheet>}
      <Toast msg={msg} />
    </AppContext.Provider>
  );
}
