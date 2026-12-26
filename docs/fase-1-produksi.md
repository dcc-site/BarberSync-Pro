# Rencana Pemasangan Fase 1 ke Produksi

Status: **Fase 1 terpasang di produksi (10 Desember 2026).** Langkah A–F selesai; pemilik
sudah mencoba aplikasi setelah pemasangan dan menyatakan aman.

## Hasil pemasangan (10 Desember 2026)

| # | Hasil |
|---|---|
| A | Cek awal: semua syarat terpenuhi (lihat di bawah). |
| B | Latihan di produksi: `LATIHAN_BERHASIL`. 23 tabel data dan 13 hasil fungsi sama persis untuk 4 akun staf. Setelahnya produksi diperiksa: tidak ada yang berubah. |
| C | Pasang: `FASE1_TERPASANG`, dengan pemeriksaan yang sama. Tenant `TNT-UTAMA` ("BarberSync-pro", slug `utama`), 22 kolom `tenant_id`, 22 policy, dan cadangan `cadangan_fase1` tersimpan. Jumlah transaksi (129) dan pelanggan (51) tetap. |
| D | `admin-users` versi 2 terpasang (`verify_jwt` aktif). Tanpa login ditolak 401. Versi 1 sebelumnya sama dengan kode di commit `add0e9c`. |
| E | PR #43 digabung ke `main`. Cloudflare memperbarui situs sekitar 20 detik kemudian. Uji browser di produksi: link lama dan `?toko=utama` menampilkan form (5 layanan); `?toko=tidak-ada` dan slug rusak menampilkan pesan yang benar; tanpa error. Booking lewat HTTP: tanpa slug sama persis dengan `utama`; slug tidak dikenal kosong. |
| F | Pemilik login dan memeriksa aplikasi setelah pemasangan: aman, tidak ada masalah.
| | Peringatan keamanan Supabase: peringatan "RLS tanpa policy" hilang. Yang tersisa adalah peringatan fungsi yang memang dipanggil aplikasi (sesuai rancangan, ditambah `public_tenant_info`) dan perlindungan password bocor (sudah ada sebelumnya). |

Sidik struktur produksi sesudah Fase 1 sama dengan database dari semua migrasi di repo, kecuali
hash `function` karena komentar `payroll_split` (lihat cek awal).

```
column      241  97eae7924f1822ef049df73c0014d195
constraint   74  0b446062f3e8bc64c9c34bf11d67f3c7
func_grant   98  9c49fcddbfcda418ee965b09d1c23cb5
function     98  9d230149306ab7293a9fa60b07d2f5a6   (repo: 46d6b08f...)
index        46  3bb1d9cae518960af9e5bffb083dd331
policy       24  458c9d9bca7e70a433e2ad96e3b0c07a
rls          24  30fe725ca54c6311d18fd6b33767da43
table_grant 168  ef3718813a56e23c14e0f9fff496f3e2
trigger       2  373ff6ce7d207fdca93283a14aa9c6e4
```

## Ringkasan untuk pemilik

- **Yang berubah:** database toko Anda mendapat "wadah toko" (tenant) dan pagar antar toko.
  Fungsi pengelola akun staf ikut diperbarui, begitu juga halaman booking yang sekarang
  mengenali link `?toko=`.
- **Yang tidak berubah:** tampilan dan isi aplikasi, login staf, data, dan link booking lama.
  Untuk toko Anda hasilnya harus sama persis dengan sekarang, dan ini diperiksa otomatis.
- **Waktu:** sebaiknya malam hari setelah toko tutup. Perubahan database sendiri hanya
  beberapa detik. Selama itu aplikasi menunggu sebentar, tidak error. Seluruh rangkaian
  termasuk pemeriksaan sekitar 30–45 menit.
- **Pengaman:**
  1. Semua perubahan database dikirim sekaligus. Bila satu pemeriksaan saja gagal,
     semuanya otomatis dibatalkan, seolah tidak pernah terjadi.
  2. Sebelum mengubah, naskah membuat cadangan lengkap di dalam database
     (schema `cadangan_fase1`).
  3. Ada naskah **mundur** yang sudah diuji untuk mengembalikan keadaan seperti sebelum
     Fase 1, tanpa kehilangan data yang masuk setelahnya.
  4. Sebelum sungguhan, naskah dijalankan sekali dalam **mode latihan** di produksi.
     Hasilnya sama dengan sungguhan, tetapi otomatis dibatalkan di akhir.

## Urutan langkah

Setiap langkah yang menyentuh produksi dikerjakan hanya setelah Anda setuju.

| # | Kapan | Langkah | Mengubah produksi? |
|---|---|---|---|
| A | kapan saja | **Cek awal**: membaca keadaan produksi (versi migrasi, tabel, jumlah akun). | Tidak (hanya membaca) |
| B | malam, toko tutup | **Latihan** di produksi: naskah lengkap dijalankan lalu dibatalkan. | Tidak (dibatalkan otomatis; tabel terkunci beberapa detik) |
| C | langsung setelah B | **Pasang** database. | Ya |
| D | langsung setelah C | Pasang fungsi server `admin-users` versi baru. | Ya |
| E | setelah D | Gabungkan cabang kerja ke `main` (halaman booking baru, lewat pull request). | Ya (Cloudflare memperbarui situs) |
| F | setelah E | **Uji bersama**: Anda login dan membuka dashboard, kasir, booking, dan laporan. Saya memeriksa log dan peringatan keamanan Supabase. | Tidak |

Langkah C dan D harus berurutan: fungsi `admin-users` baru membaca kolom `tenant_id`, yang
baru ada setelah C. Fungsi lama tetap bekerja benar setelah C, jadi jeda di antaranya aman.

### Bila ada masalah

| Masalah muncul setelah | Yang dilakukan |
|---|---|
| B atau C gagal | Tidak perlu apa-apa: kiriman otomatis dibatalkan. Saya laporkan sebabnya. |
| D | Pasang lagi `admin-users` versi sebelumnya (kode di commit `add0e9c`). |
| E | Batalkan penggabungan di `main` (revert); Cloudflare kembali ke situs lama. |
| Aplikasi bermasalah setelah C | Urutan mundur: kembalikan `main` (bila E sudah), kembalikan `admin-users`, lalu jalankan `kembali.sql` (latihan dulu, lalu mode `mundur`). |

## Hasil cek awal (langkah A, 10 Desember 2026, hanya membaca)

- PostgreSQL 17.12. Ada 42 migrasi, dan daftar versinya **sama persis** dengan repo sampai
  `20261207090000`.
- Belum ada tabel `tenants`, schema `cadangan_fase1`, role `barbersync_app`, atau kolom `tenant_id`.
- 23 tabel dan 94 fungsi, semuanya milik `postgres`; belum ada policy RLS.
- 4 akun staf aktif. Kira-kira 129 transaksi, 51 pelanggan, 7 booking. Ukuran database 14 MB.
- Sidik struktur produksi dibandingkan dengan database lokal yang dibangun dari migrasi yang sama:
  kolom, constraint, index, RLS, hak akses tabel/fungsi, dan trigger **sama**. Satu-satunya beda
  adalah teks fungsi `payroll_split`: di produksi dua baris komentar tidak ada, isi logikanya sama
  persis. Ini tidak memengaruhi Fase 1 (fungsi itu hanya dipindah pemiliknya), dan naskah mundur
  memakai salinan dari produksi sendiri.

Sidik struktur produksi saat ini (sebelum Fase 1):

```
column      213  7f31fa3bc3ea42f88f131da3dd4149ef
constraint   44  2d13bc5e762f3ad2a55b1d0df2542785
func_grant   94  952885c698c366b7af4db004a3b9f4f8
function     94  0c5d0dc40b422ca43a988041bf9d025d   (repo: d32721aa..., beda komentar payroll_split)
index        40  6745e4770dc9b4b9bb5ab940857c16c6
rls          23  d282176f7a237f2ac7bd98f7b8d06811
table_grant 161  13f1ab6f293182551939e121feef6b58
trigger       2  373ff6ce7d207fdca93283a14aa9c6e4
```

## Naskah (folder `supabase/rollout/fase1/`)

| File | Isi |
|---|---|
| `cek_awal.sql` | Langkah A, hanya membaca. |
| `buat_naskah.py` | Menyusun naskah B/C: `python3 buat_naskah.py latihan` atau `pasang`. Isi 7 migrasi diambil apa adanya dari `supabase/migrations` dan dicatat di riwayat migrasi dengan versi dan isi yang sama seperti staging. |
| `awal.sql`, `sidik.sql`, `akhir.sql` | Bagian naskah B/C (lihat di bawah). |
| `kembali.sql` | Naskah mundur. Baris pertama: mode `latihan` (bawaan) atau `mundur`. |
| `uji_lokal.sh` | Gladi resik di PostgreSQL lokal. |

### Isi naskah pasang

1. **Syarat awal**, berhenti bila tidak terpenuhi: PostgreSQL 15+; belum ada tabel `tenants`,
   schema `cadangan_fase1`, atau role `barbersync_app`; migrasi terakhir `20261207090000`;
   22 tabel toko ada dan belum punya `tenant_id`.
2. Mengunci 23 tabel (`lock_timeout` 10 detik; bila aplikasi sedang menulis lama, kiriman batal
   dan bisa diulang).
3. **Cadangan** di schema `cadangan_fase1`. Isinya salinan isi 23 tabel, definisi, pemilik, dan
   hak akses semua fungsi, constraint, status RLS, dan policy. Hak akses ke schema ini dicabut
   dari `anon`, `authenticated`, dan `service_role`.
4. **Sidik sebelum**: isi tiap tabel, serta hasil `get_all_app_data`, `get_my_profile`, dan
   `get_live_updates` untuk **setiap akun staf**, plus `public_booking_options` untuk pengunjung
   booking. Semuanya dipanggil sebagai role aplikasi sebenarnya. Tiap panggilan dibatalkan
   setelah dicatat (`get_my_profile` menulis log LOGIN).
5. Tujuh migrasi Fase 1 dan catatan riwayatnya.
6. **Sidik sesudah**, lalu pemeriksaan akhir:
   - ada tepat satu tenant `TNT-UTAMA`;
   - semua baris lama milik `TNT-UTAMA`;
   - 22 policy `tenant_isolation`;
   - pemilik fungsi benar;
   - booking tanpa slug mengarah ke toko utama;
   - riwayat migrasi lengkap;
   - **sidik sesudah sama persis dengan sebelum**.

   Saat membandingkan hasil fungsi, kunci `tenant_id` yang memang baru diabaikan, begitu juga
   urutan baris yang kunci urutnya kembar. Tampilan aplikasi tidak membaca kolom secara
   menyeluruh, sehingga kolom tambahan `tenant_id` tidak memengaruhinya.
7. Mode latihan selalu berhenti dengan `LATIHAN_BERHASIL` dan membatalkan semuanya.

Seluruh naskah dikirim sebagai satu kiriman SQL. Sudah diuji di staging bahwa kiriman seperti
ini berlaku semua atau tidak sama sekali.

### Naskah mundur

Syaratnya: masih satu tenant dan semua baris milik `TNT-UTAMA`, agar data toko tidak tercampur.
Urutannya:
1. buang policy baru dan kolom `tenant_id` (default, foreign key, dan kunci yang memakainya
   ikut terbuang);
2. pasang lagi constraint lama;
3. kembalikan isi, pemilik, dan hak akses fungsi lama, lalu buang fungsi baru;
4. buang tabel `tenants` dan role `barbersync_app`;
5. kembalikan status RLS dan hapus catatan riwayat migrasi Fase 1.

Di akhir, struktur dibandingkan dengan cadangan. Data yang ditulis aplikasi setelah Fase 1
tetap ada. Schema `cadangan_fase1` tidak dihapus otomatis; hapus manual setelah yakin.

## Hasil uji

**Gladi resik lokal** (`bash supabase/rollout/fase1/uji_lokal.sh`, 10 Desember 2026):
database dibangun seperti produksi sekarang (migrasi s.d. `20261207090000`), lalu diisi data
contoh dari tes shift, bon, booking, dan jadwal: 15 akun (satu nonaktif), transaksi, dan
booking.

- Latihan: `LATIHAN_BERHASIL`, 23 tabel dan 46 hasil fungsi sama, database tidak berubah.
- Pasang: berhasil; struktur sama persis dengan database yang dibangun dari semua migrasi;
  riwayat migrasi lengkap; 7 tes multi-tenant lulus; pasang kedua kali ditolak.
- Mundur: latihan tidak mengubah apa pun; mundur sungguhan mengembalikan struktur **dan
  data** sama persis seperti sebelum pasang, termasuk riwayat migrasi.
- Jaring pengaman terbukti bekerja. Versi pertama pemeriksaan sempat menolak pemasangan
  karena (a) kolom `tenant_id` baru ikut terhitung dan (b) log LOGIN dari pemeriksaan sendiri.
  Keduanya diperbaiki di pemeriksaan, bukan di migrasi.

**Di Supabase staging** (semua dibatalkan, tidak ada sisa):
- kiriman berisi beberapa perintah lalu error membatalkan semuanya;
- membuat dan menghapus role seperti yang dilakukan naskah mundur berhasil;
- `cek_awal.sql` berjalan.

Staging sudah berisi Fase 1 dari migrasi biasa, jadi naskah pasang dan mundur tidak bisa
dijalankan utuh di sana. Latihan di produksi (langkah B) menjadi uji terakhir pada data asli.

## Setelah terpasang

- Perbarui sidik jari produksi di `supabase/README.md`.
- ~~Hapus schema `cadangan_fase1` setelah beberapa hari berjalan normal (dengan persetujuan)~~:
  dihapus 26 Desember 2026 dengan persetujuan pemilik. `kembali.sql` tidak bisa dipakai lagi di
  produksi (cadangannya sudah tidak ada, dan tokonya sudah lebih dari satu).
- Belum dikerjakan, menunggu keputusan:
  - ~~cara membuat tenant baru beserta pengaturan awalnya~~: dikerjakan, lihat
    `docs/pendaftaran-toko.md` (terpasang di staging);
  - alamat `/t/<slug>` untuk aplikasi staf;
  - foreign key untuk rujukan teks yang belum terkunci;
  - nomor invoice yang bisa bentrok bila dua kasir menyimpan di detik yang sama.
