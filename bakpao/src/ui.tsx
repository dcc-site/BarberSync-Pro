import { createContext, useContext, useEffect, useState, type ReactNode } from 'react';
import type { Role, User } from './db';
import { UserError } from './actions';

/* ---------- Hak akses ---------- */
export type Cap =
  | 'kasir' | 'pesanan' | 'tutup_kas' | 'tutup_stok' | 'titipan' | 'pelanggan'
  | 'produksi' | 'bahan' | 'pengeluaran' | 'harga' | 'grosir' | 'batal_transaksi' | 'laporan' | 'backup' | 'pengguna';
const SELLER: Cap[] = ['kasir', 'pesanan', 'tutup_kas', 'tutup_stok', 'titipan', 'pelanggan'];
export const can = (role: Role | undefined, cap: Cap) => role === 'pemilik' || (role === 'penjual' && SELLER.includes(cap));

/* ---------- Navigasi ---------- */
export type Tab = 'beranda' | 'kasir' | 'pesanan' | 'produksi' | 'lainnya' | 'stok' | 'pelanggan' | 'keuangan' | 'laporan' | 'pengaturan';
export const TITLE: Record<Tab, string> = {
  beranda: 'Beranda', kasir: 'Kasir', pesanan: 'Pesanan', produksi: 'Produksi', lainnya: 'Menu lainnya',
  stok: 'Stok', pelanggan: 'Pelanggan', keuangan: 'Keuangan', laporan: 'Laporan', pengaturan: 'Pengaturan'
};
export const NAV: Record<Role, [Tab, string, IconName][]> = {
  pemilik: [['beranda', 'Beranda', 'home'], ['kasir', 'Kasir', 'cash'], ['pesanan', 'Pesanan', 'ord'], ['produksi', 'Produksi', 'prod'], ['lainnya', 'Lainnya', 'more']],
  penjual: [['kasir', 'Kasir', 'cash'], ['pesanan', 'Pesanan', 'ord'], ['stok', 'Stok', 'box'], ['pelanggan', 'Pelanggan', 'ppl'], ['keuangan', 'Tutup kas', 'wal']]
};
/** Tab yang boleh dibuka per peran. */
export const allowedTab = (role: Role, t: Tab) =>
  role === 'pemilik' || ['kasir', 'pesanan', 'stok', 'pelanggan', 'keuangan'].includes(t);

/* ---------- Konteks aplikasi ---------- */
interface AppCtx {
  user: User;
  tab: Tab;
  go: (t: Tab) => void;
  sheet: (content: ReactNode) => void;
  close: () => void;
  toast: (msg: string) => void;
  /** Jalankan aksi; pesan kesalahan tampil sebagai toast. */
  run: <T>(f: () => Promise<T>, ok?: string) => Promise<{ ok: boolean; value?: T }>;
  logout: () => void;
}
export const AppContext = createContext<AppCtx | null>(null);
export const useApp = () => {
  const v = useContext(AppContext);
  if (!v) throw new Error('AppContext');
  return v;
};

export function errorText(e: unknown) {
  if (e instanceof UserError) return e.message;
  if (e instanceof Error) return e.message;
  return String(e);
}

/* ---------- Komponen kecil ---------- */
export function Toast({ msg }: { msg: string | null }) {
  return msg ? <div className="toast" role="status">{msg}</div> : null;
}

export function Sheet({ children, onClose }: { children: ReactNode; onClose: () => void }) {
  useEffect(() => {
    const k = (e: KeyboardEvent) => e.key === 'Escape' && onClose();
    window.addEventListener('keydown', k);
    return () => window.removeEventListener('keydown', k);
  }, [onClose]);
  return (
    <div className="ov" onClick={e => e.target === e.currentTarget && onClose()}>
      <div className="sheet" role="dialog" aria-modal="true"><div className="grab" />{children}</div>
    </div>
  );
}

export type IconName = 'home' | 'cash' | 'ord' | 'prod' | 'more' | 'box' | 'ppl' | 'wal' | 'chart' | 'gear';
const IC: Record<IconName, ReactNode> = {
  home: <path d="M3 11l9-7 9 7v9a1 1 0 0 1-1 1h-5v-6H9v6H4a1 1 0 0 1-1-1z" />,
  cash: <><rect x="3" y="6" width="18" height="12" rx="2" /><circle cx="12" cy="12" r="2.5" /></>,
  ord: <><path d="M6 3h12v18l-3-2-3 2-3-2-3 2z" /><path d="M9 8h6M9 12h6" /></>,
  prod: <><path d="M4 10h16v3a8 8 0 0 1-16 0z" /><path d="M8 6c0-2 2-2 2-4M12 6c0-2 2-2 2-4" /></>,
  more: <><circle cx="5" cy="12" r="1.6" /><circle cx="12" cy="12" r="1.6" /><circle cx="19" cy="12" r="1.6" /></>,
  box: <><path d="M3 7l9-4 9 4v10l-9 4-9-4z" /><path d="M3 7l9 4 9-4M12 11v10" /></>,
  ppl: <><circle cx="9" cy="8" r="3.5" /><path d="M2 20c1-4 4-6 7-6s6 2 7 6" /><path d="M16 4.5a3.5 3.5 0 0 1 0 7M18 14c2 1 3.5 3 4 6" /></>,
  wal: <><rect x="3" y="6" width="18" height="14" rx="2" /><path d="M3 10h18M16 15h2" /></>,
  chart: <path d="M4 20V10M10 20V4M16 20v-7M22 20H2" />,
  gear: <><circle cx="12" cy="12" r="3" /><path d="M12 2v3M12 19v3M2 12h3M19 12h3M4.9 4.9l2.1 2.1M17 17l2.1 2.1M4.9 19.1L7 17M17 7l2.1-2.1" /></>
};
export const Icon = ({ name }: { name: IconName }) => (
  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.9" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">{IC[name]}</svg>
);

/** Ilustrasi bakpao kukus: lipatan di atas, kilau, cap warna varian, uap. */
export const Bun = ({ color, steam = false }: { color: string; steam?: boolean }) => (
  <svg viewBox="0 0 70 60" aria-hidden="true">
    <ellipse cx="35" cy="54" rx="24" ry="4" fill="#7a2140" opacity=".14" />
    {steam && <g stroke="#fff" strokeWidth="2.4" strokeLinecap="round" fill="none" opacity=".9">
      <path d="M26 12c-3-3 3-5 0-8" /><path d="M35 9c-3-3 3-5 0-8" /><path d="M44 12c-3-3 3-5 0-8" />
    </g>}
    <path d="M9 44c0-15 11.5-27 26-27s26 12 26 27c0 4.5-3.5 7-8 7H17c-4.5 0-8-2.5-8-7z" fill="#fffaf4" />
    <path d="M9 44c0 4.5 3.5 7 8 7h36c4.5 0 8-2.5 8-7 0 1-1 2.5-3 3.2C52 48 18 48 12 47.2 10 46.5 9 45 9 44z" fill="#f1dcc8" />
    <g stroke="#ead4bf" strokeWidth="1.6" strokeLinecap="round" fill="none">
      <path d="M35 19c-1 5 0 9 0 9" /><path d="M27 21c1 4 4 7 6 8" /><path d="M43 21c-1 4-4 7-6 8" />
      <path d="M21 26c3 3 7 4 12 4" /><path d="M49 26c-3 3-7 4-12 4" />
    </g>
    <path d="M17 33c2-6 6-9.5 11-11" stroke="#fff" strokeWidth="4.5" strokeLinecap="round" fill="none" />
    <circle cx="35" cy="29" r="5.2" fill={color} />
    <circle cx="33.4" cy="27.4" r="1.6" fill="#fff" opacity=".55" />
  </svg>
);

/** Ubin bakpao berlatar pastel dari warna varian. */
export const Thumb = ({ color, small }: { color: string; small?: boolean }) => (
  <span className={'thumb' + (small ? ' sm' : '')} style={{ '--c': color } as React.CSSProperties}><Bun color={color} /></span>
);

/** Lelehan krim di atas layar login/penyiapan. */
/** Bakpao kecil untuk dirangkai di dalam SVG lain. */
const BunShape = ({ color }: { color: string }) => (
  <g>
    <path d="M9 44c0-15 11.5-27 26-27s26 12 26 27c0 4.5-3.5 7-8 7H17c-4.5 0-8-2.5-8-7z" fill="#fffaf4" />
    <path d="M9 44c0 4.5 3.5 7 8 7h36c4.5 0 8-2.5 8-7 0 1-1 2.5-3 3.2C52 48 18 48 12 47.2 10 46.5 9 45 9 44z" fill="#f1dcc8" />
    <g stroke="#ead4bf" strokeWidth="1.6" strokeLinecap="round" fill="none"><path d="M35 19c-1 5 0 9 0 9" /><path d="M27 21c1 4 4 7 6 8" /><path d="M43 21c-1 4-4 7-6 8" /></g>
    <path d="M17 33c2-6 6-9.5 11-11" stroke="#fff" strokeWidth="4.5" strokeLinecap="round" fill="none" />
    <circle cx="35" cy="29" r="5.2" fill={color} />
  </g>
);

/** Dua bakpao bertumpuk di pojok kanan bawah kartu banner (.hero). */
export const HeroArt = ({ a = '#ffc94d', b = '#7a9a3a' }: { a?: string; b?: string }) => (
  <svg className="art" viewBox="0 0 140 120" aria-hidden="true">
    <g transform="translate(46 34) scale(1.35)"><BunShape color={a} /></g>
    <g transform="translate(6 52) scale(1.05)"><BunShape color={b} /></g>
  </svg>
);

/** Kartu banner bergradien: label kecil, angka besar, pil keterangan, ilustrasi. */
export function Hero({ label, value, meta, tone, art }: { label: ReactNode; value: ReactNode; meta?: ReactNode[]; tone?: 'peach' | 'berry'; art?: [string, string] }) {
  return (
    <div className={'hero ' + (tone || '')}>
      <i className="dot" style={{ width: 120, height: 120, right: -30, top: -40 }} />
      <i className="dot" style={{ width: 14, height: 14, right: 120, top: 96 }} />
      <span>{label}</span>
      <b>{value}</b>
      {meta && <div className="meta">{meta.map((m, i) => <em key={i}>{m}</em>)}</div>}
      <HeroArt a={art?.[0]} b={art?.[1]} />
    </div>
  );
}

const PASTEL = ['#f0567e', '#ffa07a', '#ffc94d', '#7a9a3a', '#6fa8dc', '#b07cc6', '#8b5a3c'];
/** Warna pastel tetap untuk sebuah nama (avatar bahan, warung). */
export const tint = (s: string) => PASTEL[[...s].reduce((a, c) => a + c.charCodeAt(0), 0) % PASTEL.length];

export const Drip = () => (
  <svg className="drip" viewBox="0 0 400 110" preserveAspectRatio="none" aria-hidden="true">
    <path fill="#fff7ef" d="M0 0h400v46c-10 0-14 8-14 22s-6 22-15 22-14-8-14-22V58c0-8-5-13-12-13s-12 5-12 13v8c0 9-5 15-12 15s-12-6-12-15V54c0-6-4-10-10-10s-10 4-10 10v34c0 10-6 17-14 17s-14-7-14-17V60c0-8-5-14-12-14s-12 6-12 14v4c0 8-5 13-11 13s-11-5-11-13v-8c0-7-5-12-11-12s-11 5-11 12v22c0 9-6 15-13 15s-13-6-13-15V58c0-8-5-13-12-13s-12 5-12 13v6c0 7-5 12-11 12S27 71 27 64v-8c0-6-4-10-10-10S7 50 7 56v6c0 4-3 7-7 7z" />
    <g fill="#f0567e" opacity=".9"><rect x="60" y="14" width="10" height="3" rx="1.5" transform="rotate(25 65 15)" /><rect x="150" y="24" width="10" height="3" rx="1.5" transform="rotate(-30 155 25)" fill="#7ac8ff" /><rect x="240" y="12" width="10" height="3" rx="1.5" transform="rotate(40 245 13)" fill="#ffc94d" /><rect x="320" y="26" width="10" height="3" rx="1.5" transform="rotate(-15 325 27)" fill="#8be0a4" /><rect x="105" y="32" width="9" height="3" rx="1.5" transform="rotate(60 110 33)" fill="#b38bff" /><rect x="285" y="34" width="9" height="3" rx="1.5" transform="rotate(10 290 35)" /></g>
  </svg>
);

export const Arrow = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.4" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M5 12h14M13 6l6 6-6 6" /></svg>;
export const Check = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="3" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7.5" /></svg>;
export const LogoutIcon = () => <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M15 4h3a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2h-3M10 16l-4-4 4-4M6 12h10" /></svg>;

/** Tombol ajakan utama: teks di kiri, panah bulat di kanan. */
export function Cta({ children, onClick, disabled }: { children: ReactNode; onClick: () => void; disabled?: boolean }) {
  return <button className="btn full cta" onClick={onClick} disabled={disabled}><span>{children}</span><span className="arr"><Arrow /></span></button>;
}

export function Stepper({ value, onChange, step = 1, label, min = 0 }: { value: number; onChange: (n: number) => void; step?: number; label: string; min?: number }) {
  const [txt, setTxt] = useState(String(value));
  useEffect(() => setTxt(String(value)), [value]);
  return (
    <div className="step">
      <button type="button" onClick={() => onChange(Math.max(min, value - step))} aria-label={'Kurangi ' + label}>−</button>
      <input className="i num" inputMode="numeric" value={txt} aria-label={label}
        onChange={e => setTxt(e.target.value)}
        onBlur={() => onChange(Math.max(min, parseInt(txt.replace(/\D/g, '')) || 0))} />
      <button type="button" onClick={() => onChange(value + step)} aria-label={'Tambah ' + label}>+</button>
    </div>
  );
}

/** Input angka Rupiah dengan pemisah ribuan. */
export function MoneyInput({ value, onChange, id, placeholder = '0', autoFocus }: { value: number; onChange: (n: number) => void; id?: string; placeholder?: string; autoFocus?: boolean }) {
  return (
    <input className="i num" style={{ textAlign: 'left' }} id={id} inputMode="numeric" placeholder={placeholder} autoFocus={autoFocus}
      value={value ? value.toLocaleString('id-ID') : ''}
      onChange={e => onChange(parseInt(e.target.value.replace(/\D/g, '')) || 0)} />
  );
}

export const Empty = ({ children }: { children: ReactNode }) => <div className="empty">{children}</div>;

export function Seg<T extends string>({ value, options, onChange, style }: { value: T; options: [T, string][]; onChange: (v: T) => void; style?: React.CSSProperties }) {
  return (
    <div className="seg" style={style} role="tablist">
      {options.map(([k, l]) => <button key={k} type="button" role="tab" aria-selected={value === k} className={value === k ? 'on' : ''} onClick={() => onChange(k)}>{l}</button>)}
    </div>
  );
}

export function Chips<T extends string>({ value, options, onChange, wrap }: { value: T; options: [T, string][]; onChange: (v: T) => void; wrap?: boolean }) {
  return (
    <div className={'chips' + (wrap ? ' wrap' : '')}>
      {options.map(([k, l]) => <button key={k} type="button" className={'chip ' + (value === k ? 'on' : '')} onClick={() => onChange(k)}>{l}</button>)}
    </div>
  );
}

export const METHOD_LABEL = { tunai: 'Tunai', qris: 'QRIS', transfer: 'Transfer' } as const;
