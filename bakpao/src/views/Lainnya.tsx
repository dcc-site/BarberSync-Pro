import { Icon, useApp, type IconName, type Tab } from '../ui';

const ITEMS: [Tab, string, IconName, string][] = [
  ['stok', 'Stok', 'box', 'Bakpao, bahan, titipan'],
  ['pelanggan', 'Pelanggan', 'ppl', 'Member dan grosir'],
  ['keuangan', 'Keuangan', 'wal', 'Pengeluaran, tutup kas'],
  ['laporan', 'Laporan', 'chart', 'Laba, terlaris, jam ramai'],
  ['pengaturan', 'Pengaturan', 'gear', 'Harga, pengguna, backup']
];

export function Lainnya() {
  const app = useApp();
  return (
    <div className="menu">
      {ITEMS.map(([k, l, i, d]) => <button key={k} onClick={() => app.go(k)}><Icon name={i} /><b>{l}</b><span>{d}</span></button>)}
    </div>
  );
}
