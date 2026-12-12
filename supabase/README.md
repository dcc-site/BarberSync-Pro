# Database BarberSync (Supabase)

Seluruh struktur database (tabel, fungsi, hak akses, RLS, trigger, data awal) tercatat
sebagai migrasi di `migrations/`, sesuai riwayat yang tersimpan di Supabase
(`supabase_migrations.schema_migrations`).

## Aturan perubahan database
1. Setiap perubahan struktur dibuat sebagai **file migrasi baru** di `migrations/`
   dengan format `YYYYMMDDHHMMSS_nama_singkat.sql`. Jangan mengubah file lama.
2. Uji dulu secara lokal (lihat di bawah), lalu di staging, baru di produksi.
3. Nama dan versi migrasi di repo harus sama dengan yang tercatat di Supabase.
4. **Multi-tenant (sejak Desember 2026).** Data tiap toko dipisah oleh Row Level Security
   (lihat `docs/fase-1-persiapan.md`). Untuk setiap objek baru:
   - Fungsi baru di schema `public`: tambahkan `alter function ... owner to barbersync_app;`.
     Fungsi milik `postgres` melewati RLS dan bisa membocorkan data antar toko.
     `tests/tenant_isolation_test.sql` gagal bila ada yang lupa. Pengecualian: fungsi `platform_*`
     (khusus pengelola platform) sengaja milik `postgres`, dan EXECUTE-nya hanya untuk `service_role`.
   - Tabel data toko baru: kolom `tenant_id text not null default coalesce(current_tenant_id(),
     default_tenant_id()) references tenants(id)`, `grant select, insert, update, delete ...
     to barbersync_app`, dan policy `tenant_isolation` seperti tabel lain.
   - Menulis `shop_settings`/`permissions`: kuncinya `(tenant_id, key)` / `(tenant_id, role)`.
   - Foreign key baru antar tabel toko: `foreign key (tenant_id, x_id) references induk(tenant_id, id)`,
     dengan `on delete set null (x_id)` bila perlu dikosongkan (jangan sampai `tenant_id` ikut kosong).
   - Jangan pernah memberi role `barbersync_app` ke `authenticator`, `anon`, atau `authenticated`.

## Menguji migrasi secara lokal
Membangun ulang database dari nol di PostgreSQL lokal sementara, lalu mencetak
sidik jari strukturnya:

```bash
bash supabase/verify/verify.sh
```

- `verify/supabase_stub.sql` — tiruan minimal lingkungan bawaan Supabase
  (role `anon`/`authenticated`/`service_role`, schema `auth`, `auth.uid()`, hak akses bawaan).
- `verify/fingerprint.sql` — sidik jari struktur. Jalankan juga di Supabase
  (SQL Editor); bila semua hash sama, struktur repo identik dengan database asli.

Sidik jari produksi per 12 Desember 2026 (migrasi terakhir `20261212073810`, 62 migrasi). Semua
sama dengan hasil `verify.sh` kecuali `function`: di produksi dua baris komentar di `payroll_split`
tidak ada (logika sama; 117 fungsi lainnya identik). Staging identik dengan produksi untuk `function`.

```
column      278  e7381aa431ad42cfcd628db30676efb8
constraint   96  5a14b0d5ac8487e009d12d8fad5785f8
func_grant  118  9d83ef4a9f4c9dca790ded2e3b61ad3b
function    118  6fef932091f98232fb276bee2b546187   (verify.sh: 1c1cead814379ba7f9cbc35c7612efd9)
index        53  a50a6192b3e6f76a5c82b833ca0a88ce
policy       26  5efc331cc57c9cc9de9b28dafeccb180
rls          27  d894d892b906ab3731945fbfff3f9aef
table_grant 189  d70de56d2bca75c9b5d86b33656af758
trigger       2  373ff6ce7d207fdca93283a14aa9c6e4
```

Poin di struk (migrasi `20261212073810`): `transactions.points_earned`, `points_redeemed`, `points_balance`
diisi `create_transaction` bila ada pelanggan terdaftar (null untuk tamu dan transaksi lama), sehingga
cetak ulang struk menampilkan poin saat transaksi. Tampil di struk bila `receipt_show_points` bukan `0`.

DP booking online (migrasi `20261211235041`): pengaturan `dp_*` di `shop_settings` (bawaan mati),
`appointments.dp_status` none/unpaid/paid/waived/used/forfeited/refunded. Booking `unpaid` lewat
`dp_due_at` diabaikan saat menghitung slot dan dibatalkan oleh `expire_unpaid_dp()` (dipanggil di
`get_all_app_data` dan `public_create_booking`). DP `paid` dipotong di `create_transaction`
(`transactions.dp_amount`, `dp_shift_id`); kas laci di `shift_cash_summary` ikut menyesuaikan.

Nomor invoice (`create_transaction`, migrasi `20261210032603`): kunci antrean per toko, dan nomor
urut harian = nomor tertinggi hari itu + 1 (format `INV-YYYYMMDD-0001`; lebih dari 4 digit bila
lewat 9999). Dipasang di produksi 10 Desember 2026. Fungsinya identik dengan staging, dan untuk
9 hari data yang ada, nomor berikutnya sama dengan cara lama.

Arsip & rujukan ketat (migrasi `20261210054759`): menghapus staf atau pelanggan yang sudah punya
riwayat (transaksi, shift, bon, booking, dll.) mengarsipkannya (`archived_at`); riwayat dan laporan
tetap utuh. Layanan yang sudah dipakai booking dan produk yang punya riwayat stok/penjualan tidak
bisa dihapus (nonaktifkan saja). Foreign key per toko menjaga rujukan booking, shift, bon, item
transaksi, dan riwayat stok. Dipasang di produksi 10 Desember 2026; saat itu 14 data sisa dibersihkan
(7 jadwal kerja milik barber yang sudah dihapus, 7 booking milik pelanggan yang sudah dihapus).

Paket langganan (migrasi `20261210090450`): tabel `plans` (Basic, Pro, Bisnis, dan Internal untuk
toko utama) dan kolom paket di `tenants` (`plan`, `plan_until`, `is_trial`, tambahan cabang/staf,
diskon, catatan). Fitur di luar paket dikunci di database (`plan_has`/`plan_assert`, juga lewat
`has_module`), batas staf dan cabang aktif ditegakkan di `save_barber`/`save_branch`. Setelah
`plan_until` lewat ada masa tenggang 7 hari; sesudahnya toko hanya-baca (`app_assert` menolak
semua penyimpanan, `app_assert_view` untuk laporan). Toko baru mendapat masa coba Pro 14 hari.
Paket diatur pengelola platform lewat Kelola Toko (aksi `set_plan`). Nomor WhatsApp untuk tombol
upgrade disimpan di tabel `platform_settings` (kunci `contact_wa`), diisi lewat SQL Editor.
Dipasang di produksi 10 Desember 2026; toko utama memakai paket Internal (semua fitur, tanpa batas).
Batas cabang (migrasi `20261210093018`): Basic 1, Pro 2, Bisnis 5; di atasnya lewat tambahan cabang.

Toko satu cabang (migrasi `20261210154218`): staf yang belum ditugaskan ke cabang otomatis bekerja
di cabang satu-satunya (`single_active_branch()`, dipakai `my_work_branch()` dan `barber_branch_on()`).
Toko dengan beberapa cabang aktif tetap wajib menugaskan staf. Ditemukan saat uji coba alur toko baru
di produksi 10 Desember 2026 (daftar toko, tambah staf, shift, transaksi, booking online, atur paket;
semua data uji sudah dihapus), dipasang di produksi hari yang sama.

Aturan password (edge function `admin-users` dan `platform-tenants`, juga di aplikasi): password baru
minimal 8 karakter dan berisi huruf dan angka. Password akun yang sudah ada tidak diubah.

Slot booking otomatis (migrasi `20261210162300`): pengaturan toko `booking_auto_open` (diatur Owner
di halaman Jadwal Kerja). Bila `'true'`, `barber_booking_open()` juga menganggap terbuka setiap hari
kerja barber menurut jadwal mingguan (`barber_window`), dengan jam dan kuota/hari dari jadwal itu.
Slot tanggal khusus tetap mengalahkan; libur mingguan dan libur seharian tetap tertutup. Bawaannya
mati. Dipasang di produksi 11 Desember 2026.

Halaman Syarat & Ketentuan (`barbersync-v2/syarat.html`) dan Kebijakan Privasi
(`barbersync-v2/privasi.html`), ditautkan dari halaman masuk dan halaman booking.

Pengumuman platform (migrasi `20261210163919`): pengelola platform menulis pengumuman di Kelola
Toko (edge function `platform-tenants`, aksi `set_announcement` -> `platform_set_announcement`,
hanya service_role). `public_announcement()` (anon & authenticated) memberikan pengumuman yang masih
berlaku; aplikasi menampilkannya sebagai pita di semua toko dan di halaman masuk. Disimpan di
`platform_settings` (`announcement_text`, `announcement_level`, `announcement_until`).
Dipasang di produksi 11 Desember 2026.

Pemberitahuan versi baru: `barbersync-v2/version.json` berisi versi aplikasi dan catatan singkat.
Aplikasi yang terbuka memeriksanya setiap 5 menit dan saat layar dibuka kembali, lalu menawarkan
"Muat Ulang" bila versinya berubah. Setiap rilis: naikkan `CACHE` di `sw.js` dan `version` di
`version.json` (nilainya sama), dan tulis catatannya di `note`.

Halaman penawaran `/mulai` (`barbersync-v2/mulai.html`): harga paket ada di `js/landing.js`
(ubah di sana bila harga atau diskon berubah). Nomor WhatsApp tidak ditulis di kode; diambil dari
`platform_settings.contact_wa` lewat `public_platform_contact()` (migrasi `20261210213029`).
Gambar di `img/landing/` adalah tangkapan layar toko contoh di staging.

Catatan: data awal (`*_barbersync_seed_data.sql`) hanya contoh dan memakai
`on conflict do nothing`, sehingga aman di database yang sudah berisi.

## Edge Functions
- `functions/admin-users/` — membuat/mengubah/menghapus akun login staf (dipanggil dari
  menu pengguna di aplikasi). Kunci rahasia dibaca dari environment Supabase, tidak ada di kode.
  Batas toko ditegakkan di kode fungsi ini (fungsi memakai `service_role` yang melewati RLS).
- `functions/platform-tenants/` — mendaftarkan, menampilkan, menonaktifkan toko (tenant), dan
  mengatur paket langganannya.
  Hanya untuk akun yang terdaftar di tabel `platform_admins` (diisi manual lewat SQL Editor).

## Lingkungan staging
| | Produksi | Staging |
|---|---|---|
| Proyek Supabase | `BarberSync Pro` (`zjbesgtwjxjsrpbhzhhz`) | `BarberSync Staging` (`cjmmvyirrwdstegtpjme`) |
| Alamat aplikasi | https://barbersync-pro.pages.dev (branch `main`) | alamat preview Cloudflare dari branch lain |
| Data | data asli | data uji coba saja |

- `barbersync-v2/config.js` memilih database otomatis: alamat di `PRODUCTION_HOSTS`
  memakai produksi, alamat lain (preview branch, localhost) memakai staging dan
  menampilkan penanda "STAGING" di bawah layar.
- Cloudflare Pages membuat preview untuk setiap branch selain `main`
  (`<nama-branch>.barbersync-pro.pages.dev`).
- Staging dibangun dari migrasi di repo. Perbedaan yang diketahui dengan produksi:
  proyek baru memberi hak `EXECUTE` ke `service_role` (kunci admin server) untuk semua
  fungsi, sehingga hash `func_grant` berbeda. Hak `anon` dan `authenticated` sama persis.
- Proyek gratis dijeda otomatis bila tidak dipakai 7 hari; aktifkan lagi dari dashboard Supabase.
- Menerapkan migrasi baru: jalankan di staging dulu, uji di alamat preview, baru di produksi.
