# Aplikasi Manajemen Usaha Bakpao (Penjualan Offline)

Dokumen ini adalah PRD final dan desain teknis MVP. Prototipe tampilan ada di `prototype/index.html` (HTML tunggal, data contoh, state di memori). Gunakan prototipe sebagai acuan tampilan dan alur, bukan sebagai kode produksi.

## Keputusan pemilik usaha
- Platform: web PWA, offline dulu, dengan server sinkron.
- Satu toko.
- Belum punya printer struk: struk ditampilkan di layar dulu.
- Pre-order dan DP sering terjadi.
- Belum ada pelanggan berhutang.
- Pengguna: 2 peran, **pemilik** (juga bertugas di dapur) dan **penjual**.
- Tidak perlu pencatatan pajak.
- Bahasa antarmuka: Indonesia, format Rupiah, tanggal lokal.

## Stack
- React + Vite + TypeScript, dipasang sebagai PWA.
- Penyimpanan lokal: IndexedDB lewat Dexie. Semua baca/tulis ke lokal dulu.
- Server: Supabase (PostgreSQL, Auth, Row Level Security).
- Sinkron: antrean perubahan (outbox) di perangkat, dikirim saat online; tarik perubahan sejak sinkron terakhir.

## Fitur MVP
**A. Kasir:** A1 grid produk per varian · A2 keranjang · A3 tunai + kembalian · A4 catat QRIS/transfer manual · A6 diskon per item/transaksi.
**B. Pesanan:** B1 pesanan + tanggal/jam ambil · B2 status dipesan/diproduksi/siap/diambil/batal · B3 pesanan hari ini di beranda · B4 DP dan pelunasan · B5 tombol pengingat WhatsApp (wa.me, bukan otomatis).
**C. Produksi:** C1 rencana harian · C2 kebutuhan bahan dari resep · C3 catat hasil · C4 catat sisa & gagal · C5 resep per varian per adonan · C6 HPP per bakpao.
**D. Bahan baku:** D1 daftar bahan + satuan · D2 pembelian/stok masuk · D3 berkurang otomatis saat produksi · D4 peringatan stok minimum · D5 supplier & harga beli terakhir · D6 stok opname.
**E. Bakpao jadi:** E1 stok per varian · E2 tutup stok harian (jual ulang/buang) · E3 peringatan stok habis di kasir · E4 titipan warung/reseller.
**F. Pelanggan:** F1 data pelanggan · F2 riwayat pembelian · F4 harga grosir · F5 member + poin (1 poin per Rp1.000; 100 poin = potongan Rp10.000).
**G. Keuangan:** G1 ringkasan harian · G2 pengeluaran · G3 tutup kas + selisih · G4 laba kasar & bersih per periode.
**H. Laporan:** H1 harian/mingguan/bulanan · H2 terlaris & paling sepi · H3 stok & selisih opname · H4 ekspor Excel/PDF · H5 jam ramai.
**I. Pengaturan:** I1 login PIN · I2 hak akses per peran · I3 profil toko · I4 harga & varian · I5 backup & pemulihan.

**Di luar MVP:** cetak struk fisik, hutang pelanggan, paket hemat, nomor antrean, struk digital, log aktivitas, absensi, penjualan online, pajak.

## Hak akses
| Kemampuan | Pemilik | Penjual |
|---|---|---|
| Kasir, pesanan, tutup kas, tutup stok harian, titipan | ya | ya |
| Tambah pelanggan, lihat riwayat | ya | ya |
| Produksi, resep, HPP | ya | tidak |
| Bahan baku, pembelian, opname, pengeluaran | ya | tidak |
| Ubah harga/varian, ubah status grosir pelanggan | ya | tidak |
| Batalkan transaksi | ya | tidak |
| Laporan, backup, pengguna | ya | tidak |

Navigasi pemilik: Beranda, Kasir, Pesanan, Produksi, Lainnya (Stok, Pelanggan, Keuangan, Laporan, Pengaturan).
Navigasi penjual: Kasir, Pesanan, Stok (bakpao & titipan), Pelanggan, Tutup kas.
Login: pemilik dengan email + kata sandi saat menghubungkan perangkat; harian memakai PIN 4 angka.

## Aturan bisnis
- Stok **tidak** disimpan sebagai angka tunggal: dihitung dari tabel pergerakan (ledger).
- Produksi: bahan berkurang `ceil(rencana / hasil_per_adonan) × takaran`, bakpao bertambah sejumlah hasil jadi.
- Penjualan selesai: bakpao berkurang. Pembatalan (pemilik saja): baris pergerakan balik, transaksi ditandai `dibatalkan`.
- Pesanan aktif (dipesan/diproduksi/siap) **mencadangkan** stok. Tersedia = fisik − dicadangkan. Stok berkurang saat pesanan `diambil`; pesanan harus lunas sebelum diambil.
- Kasir menolak menambah item melebihi stok tersedia.
- Tutup kas: kas seharusnya = kas awal + penjualan & pembayaran pesanan tunai − pengeluaran tunai. Selisih = uang fisik − kas seharusnya.
- HPP = (biaya bahan per adonan + biaya gas/listrik per adonan) / hasil per adonan.
- Pelanggan grosir otomatis memakai harga grosir.
- Pembelian bahan juga tercatat sebagai pengeluaran kategori Bahan.
- Titipan: stok keluar saat dititip; laku dihitung dengan harga grosir; sisa kembali ke stok.

## Sinkronisasi
- ID = UUID dibuat di perangkat. Nomor transaksi berprefiks kode perangkat (`HP1-0001`), nomor pesanan `PO-xxxx`.
- Ledger (transaksi, pergerakan stok, pembayaran) hanya ditambah, tidak pernah ditimpa.
- Data master (produk, harga, resep, pelanggan): yang terbaru menang berdasarkan `updated_at`.
- Hapus = isi `deleted_at`.
- Tampilkan status sinkron di header (Tersinkron / Offline · n antre).

## Skema database
Semua tabel punya: `id uuid primary key`, `device_id text`, `created_at`, `updated_at`, `deleted_at`.

```sql
users (id, name, role check (role in ('pemilik','penjual')), pin_hash, active)
settings (id, store_name, address, phone, overhead_per_batch)
products (id, name, active)
variants (id, product_id, name, price, wholesale_price, color, active)
ingredients (id, name, unit, min_stock, last_purchase_price, supplier_id)
recipes (id, variant_id, batch_yield)
recipe_items (id, recipe_id, ingredient_id, qty_per_batch)
production_plans (id, plan_date, variant_id, planned_qty, created_by)
productions (id, production_date, variant_id, batches, produced_qty, failed_qty, created_by)
ingredient_movements (id, ingredient_id, qty, reason check (reason in ('pembelian','produksi','opname','koreksi')), ref_id, occurred_at)
variant_movements (id, variant_id, qty, reason check (reason in ('produksi','jual','pesanan_diambil','titip_keluar','titip_kembali','buang','batal_jual','koreksi')), ref_id, occurred_at)
suppliers (id, name, phone)
purchases (id, purchase_date, supplier_id, total, created_by)
purchase_items (id, purchase_id, ingredient_id, qty, unit_price)
stock_opnames (id, opname_date, ingredient_id, system_qty, physical_qty, difference, created_by)
customers (id, name, phone, is_wholesale, is_member, points)
transactions (id, transaction_no unique, customer_id null, cashier_id, subtotal, discount, total, status check (status in ('selesai','dibatalkan')), cancelled_by, cancel_reason, transaction_at)
transaction_items (id, transaction_id, variant_id, qty, unit_price, discount, note)
transaction_payments (id, transaction_id, method check (method in ('tunai','qris','transfer')), amount, cash_received)
orders (id, order_no unique, customer_id, pickup_at, status check (status in ('dipesan','diproduksi','siap','diambil','batal')), total, created_by)
order_items (id, order_id, variant_id, qty, unit_price)
order_payments (id, order_id, method, amount, paid_at)
consignments (id, outlet_name, variant_id, qty, sold_qty, returned_qty, sent_at, settled_at)
expenses (id, expense_date, category, amount, method, note, created_by)
cash_closings (id, closing_date unique, opening_cash, cash_in, cash_expenses, expected_cash, actual_cash, difference, closed_by)
stock_closings (id, closing_date, variant_id, remaining_qty, discarded_qty)
point_ledger (id, customer_id, points, reason, ref_id)
```

## Kriteria selesai MVP
- Penjualan, pesanan, produksi, dan tutup kas bisa dipakai tanpa internet minimal satu hari kerja, lalu sinkron tanpa kehilangan data.
- Stok bahan dan bakpao berubah sesuai aturan di atas.
- Menu tampil sesuai peran.
- Input satu transaksi di kasir < 5 detik; lancar di HP Android kelas menengah.
- Backup bisa diekspor dan dipulihkan di perangkat lain.
- Laporan harian cocok dengan total transaksi dan tutup kas.

## Urutan kerja yang disarankan
1. Setup proyek (Vite + React + TS + PWA), skema Dexie, data contoh.
2. Login PIN dan peran, navigasi.
3. Kasir dan stok bakpao (ledger).
4. Pesanan + pencadangan stok.
5. Produksi, resep, bahan baku, HPP.
6. Pelanggan, member, titipan.
7. Keuangan, tutup kas, laporan, ekspor.
8. Supabase: migrasi skema, RLS per peran, sinkron outbox.
9. Backup/pemulihan, uji offline, deploy.
