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

export const Bun = ({ color }: { color: string }) => (
  <svg viewBox="0 0 64 54" aria-hidden="true">
    <ellipse cx="32" cy="48" rx="25" ry="4" fill="#000" opacity=".12" />
    <path d="M6 40c0-17 12-30 26-30s26 13 26 30c0 4-3 6-7 6H13c-4 0-7-2-7-6z" fill="#fffaf2" stroke="#e5d7c2" strokeWidth="1.5" />
    <path d="M18 22c4-5 9-7 14-7" stroke="#fff" strokeWidth="4" strokeLinecap="round" opacity=".9" />
    <circle cx="32" cy="17" r="4" fill={color} />
  </svg>
);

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

export function Chips<T extends string>({ value, options, onChange }: { value: T; options: [T, string][]; onChange: (v: T) => void }) {
  return (
    <div className="chips">
      {options.map(([k, l]) => <button key={k} type="button" className={'chip ' + (value === k ? 'on' : '')} onClick={() => onChange(k)}>{l}</button>)}
    </div>
  );
}

export const METHOD_LABEL = { tunai: 'Tunai', qris: 'QRIS', transfer: 'Transfer' } as const;
