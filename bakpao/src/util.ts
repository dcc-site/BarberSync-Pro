export const uuid = (): string =>
  typeof crypto !== 'undefined' && 'randomUUID' in crypto
    ? crypto.randomUUID()
    : 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, c => {
        const r = (Math.random() * 16) | 0;
        return (c === 'x' ? r : (r & 0x3) | 0x8).toString(16);
      });

export const rp = (n: number) => 'Rp ' + Math.round(n || 0).toLocaleString('id-ID');
export const fmtQ = (n: number) => (Math.round((n || 0) * 100) / 100).toLocaleString('id-ID');
export const pad2 = (n: number) => String(n).padStart(2, '0');

/** Tanggal lokal YYYY-MM-DD. */
export const dstr = (d: Date) => d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate());
export const today = () => dstr(new Date());
export const nowIso = () => new Date().toISOString();
export const addDays = (s: string, k: number) => {
  const [y, m, d] = s.split('-').map(Number);
  return dstr(new Date(y, m - 1, d + k));
};
/** Tanggal lokal dari timestamp ISO. */
export const dayOf = (iso: string) => dstr(new Date(iso));
export const hourOf = (iso: string) => new Date(iso).getHours();
export const tgl = (s: string) => {
  const [y, m, d] = s.slice(0, 10).split('-').map(Number);
  return new Date(y, m - 1, d).toLocaleDateString('id-ID', { weekday: 'short', day: 'numeric', month: 'short' });
};
export const jam = (iso: string) => new Date(iso).toLocaleTimeString('id-ID', { hour: '2-digit', minute: '2-digit' });
/** Gabungkan tanggal + jam lokal menjadi ISO. */
export const localIso = (date: string, time: string) => {
  const [y, m, d] = date.split('-').map(Number);
  const [h, mi] = time.split(':').map(Number);
  return new Date(y, m - 1, d, h || 0, mi || 0).toISOString();
};

/** Angka dari input: menerima "1.500", "1,5", "Rp 2.000". */
export const num = (v: unknown): number => {
  let s = String(v ?? '').replace(/[^\d.,-]/g, '');
  if (s.includes(',')) s = s.replace(/\./g, '').replace(',', '.');
  else if (/^\d{1,3}(\.\d{3})+$/.test(s)) s = s.replace(/\./g, '');
  const n = parseFloat(s);
  return Number.isFinite(n) ? n : 0;
};
export const int = (v: unknown) => Math.max(0, Math.round(num(v)));

export async function sha256(text: string): Promise<string> {
  const buf = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return Array.from(new Uint8Array(buf), b => b.toString(16).padStart(2, '0')).join('');
}
/** Hash PIN dengan id pengguna sebagai garam. */
export const hashPin = (userId: string, pin: string) => sha256('bakpao:' + userId + ':' + pin);

export const sum = <T,>(xs: T[], f: (x: T) => number) => xs.reduce((a, x) => a + f(x), 0);
export const groupSum = <T,>(xs: T[], key: (x: T) => string, f: (x: T) => number) => {
  const m = new Map<string, number>();
  for (const x of xs) m.set(key(x), (m.get(key(x)) || 0) + f(x));
  return m;
};

export function download(filename: string, data: BlobPart, type: string) {
  const url = URL.createObjectURL(new Blob([data], { type }));
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 2000);
}

/** Nomor WA format internasional untuk wa.me. */
export const waNumber = (phone: string) => {
  const d = phone.replace(/\D/g, '');
  return d.startsWith('0') ? '62' + d.slice(1) : d;
};
