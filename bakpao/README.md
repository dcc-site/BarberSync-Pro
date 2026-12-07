# Bakpao Kasir — aplikasi manajemen usaha bakpao (MVP)

PWA offline-first untuk satu toko bakpao: kasir, pesanan + DP, produksi & resep, bahan baku,
stok bakpao, titipan, pelanggan/member, keuangan, tutup kas, laporan, backup.
PRD lengkap ada di [`CLAUDE.md`](CLAUDE.md); acuan tampilan di [`prototype/index.html`](prototype/index.html).

Folder ini terpisah dari aplikasi BarberSync di repo yang sama dan tidak memengaruhi deploy-nya.

## Menjalankan

```bash
cd bakpao
npm install
npm run dev        # http://localhost:5173
npm test           # tes aturan bisnis + sinkron (vitest, IndexedDB tiruan)
npm run build      # hasil di dist/ (PWA, bisa dipasang di HP)
bash scripts/verify_db.sh   # uji migrasi + RLS di PostgreSQL lokal (butuh PostgreSQL 15+)
```

Saat pertama dibuka, pilih **Toko baru** (isi nama toko, pemilik + PIN, penjual + PIN; opsional data
contoh) atau **Hubungkan ke server** untuk perangkat kedua.

## Arsitektur

| Bagian | Berkas |
|---|---|
| Skema lokal Dexie (27 tabel PRD + `outbox` + `meta`) | `src/db.ts` |
| Penulisan atomik + antrean outbox, nomor `HP1-0001` / `PO-0001` | `src/repo.ts` |
| Aturan bisnis (kasir, pesanan, produksi, pembelian, opname, titipan, tutup kas, pengguna) | `src/actions.ts` |
| Perhitungan stok dari ledger, cadangan pesanan, HPP, ringkasan & laporan | `src/logic.ts` |
| Sinkron Supabase (kirim outbox, tarik sejak kursor, LWW) | `src/sync.ts` |
| Backup/pulihkan JSON, ekspor Excel tanpa dependensi | `src/backup.ts`, `src/xlsx.ts` |
| Tampilan per menu | `src/views/*.tsx` |
| Migrasi Supabase + tes RLS | `supabase/migrations/`, `supabase/tests/` (dibuat oleh `scripts/gen_migration.py`) |

### Aturan yang diterapkan
- Stok bakpao dan bahan **tidak disimpan sebagai angka**: dijumlahkan dari `variant_movements` / `ingredient_movements`.
- Tersedia = fisik − dicadangkan pesanan aktif (dipesan/diproduksi/siap). Kasir menolak melebihi tersedia.
- Pesanan harus lunas sebelum `diambil`; saat diambil stok berkurang (`pesanan_diambil`).
- Produksi: bahan berkurang `ceil(rencana / hasil_per_adonan) × takaran`; bakpao bertambah sebanyak hasil jadi.
- Pembatalan transaksi (pemilik saja): pergerakan balik `batal_jual`, poin member ikut dibalik.
- Pembelian bahan → stok masuk, harga beli terakhir, supplier, dan pengeluaran kategori **Bahan**.
- Titipan: stok keluar saat dititip; laku dicatat sebagai transaksi harga grosir; sisa kembali.
- Member: 1 poin per Rp1.000 (ledger `point_ledger`); 100 poin = potongan Rp10.000.
- Tutup kas: seharusnya = kas awal + penjualan & pembayaran pesanan tunai − pengeluaran tunai.
- HPP = (biaya bahan per adonan + gas/listrik per adonan) ÷ hasil per adonan (harga beli terakhir).
- **Laba bersih** = pemasukan − HPP − pengeluaran selain kategori Bahan (belanja bahan sudah masuk lewat HPP,
  jadi tidak dihitung dua kali).
- Hak akses per peran mengikuti tabel PRD, di aplikasi (menu & tombol) dan di server (RLS + trigger).

### Sinkron
- ID UUID dibuat di perangkat. Setiap penulisan masuk `outbox` dalam transaksi yang sama.
- Kirim: upsert per tabel; ledger memakai `on conflict do nothing` (kirim ulang aman).
- Tarik: baris dengan `server_updated_at` > kursor per tabel. Master: `updated_at` terbaru menang (juga
  dijaga trigger `last_write_wins` di server). Hapus = `deleted_at`.
- Otomatis saat online, 1,5 detik setelah perubahan, dan tiap 30 detik. Status di header:
  `Tersinkron` / `Offline · n antre` / `Belum terhubung · n antre` / `Gagal sinkron`.
- Saat menghubungkan, kode perangkat dibuat unik (HP1, HP2, …) agar nomor transaksi tidak bentrok.
  Tutup kas memakai id turunan tanggal sehingga dua HP menimpa baris yang sama.

## Server (Supabase)
Proyek **Bakpaonanobakeri-app** (`zcynaxezgslorvrziirm`, Tokyo) sudah berisi skema: migrasi
`20261206055309_bakpao_schema` dan `20261206055323_bakpao_revoke_trigger_fn`. Alamat dan kunci publiknya
sudah terisi di `.env.production` / `.env.development`, jadi di aplikasi cukup memasukkan email + sandi pemilik.

1. Supabase → Authentication → Users → **Add user** → buat email + kata sandi pemilik (centang *Auto Confirm*).
2. Di aplikasi: Pengaturan → Perangkat dan sinkron → isi email & sandi pemilik → **Hubungkan perangkat**.
   Akun pertama yang terhubung otomatis menjadi pemilik (`claim_store`). Data lokal langsung terkirim.
3. HP lain: pilih **Hubungkan ke server** di layar awal; data toko diunduh, lalu login dengan PIN.

Akun tambahan dengan peran penjual dapat didaftarkan pemilik lewat RPC `add_member(email, 'penjual')`;
sesuai PRD, cara utama tetap menghubungkan setiap perangkat dengan akun pemilik.
Perubahan skema berikutnya: tambah file baru di `supabase/migrations/` dengan versi yang sama seperti di Supabase.

## Deploy
`npm run build` lalu unggah `dist/` ke hosting statis apa pun (Cloudflare Pages, Netlify, Vercel) dengan
fallback SPA ke `index.html`. Belum di-deploy otomatis.

## Batasan yang diketahui
- Data dimuat penuh ke memori (cukup untuk satu toko; ledger ±50 ribu baris/tahun). Bila lambat, tambahkan
  saldo awal per periode.
- Jika server menolak satu perubahan (mis. RLS), antrean berhenti dengan pesan `Gagal sinkron` sampai
  penyebabnya dibereskan.
- Ekspor PDF memakai dialog cetak browser ("Simpan sebagai PDF").
- Di luar MVP (sesuai PRD): cetak struk fisik, hutang, paket hemat, antrean, struk digital, log aktivitas, pajak.
