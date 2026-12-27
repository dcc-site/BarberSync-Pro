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

Sidik jari produksi per 25 Desember 2026 (migrasi terakhir `20261224223401`, 76 migrasi). Semua
sama dengan hasil `verify.sh` kecuali `function`: di produksi dua baris komentar di `payroll_split`
tidak ada (logika sama; 137 fungsi lainnya identik). Staging identik dengan produksi untuk `function`.

```
column      328  d1e27f6e22fed822d5ba5eb0303617a4
constraint  119  6f2895ff1afe394e9bf56099ea186292
func_grant  138  5a3f06c8e14381d7fa3573a0b0f031eb
function    138  22315fcea2e9db2d76feb6e333f05dd7   (verify.sh: 84776f9a24f47f24dee0a7710e429d7a)
index        59  985bfe945d45f142ff96bb2f086ee848
policy       30  cea2a991e392c16336d2733e8d5146a6
rls          31  af0897876692e32150dc8e8692b9ba93
table_grant 217  80557f4189a05d0cafc8514cad0b7d00
trigger       4  d2bb8ae1bdd2738140628a34b716010a
```

Peran per cabang (migrasi `20261226042829`, dipasang di staging dan produksi 26 Desember 2026): `staff_branch_roles`
menyimpan jabatan khusus staf di satu cabang. `my_role()` = jabatan yang berlaku, mengikuti cabang tugas
(`my_work_branch()`). Pemeriksaan jabatan baru harus memakai hasil `app_assert` atau `my_role()`, bukan
`profiles.role`. Staf dengan peran per cabang dibatasi ke cabang tugasnya lewat `branch_role_covers()` /
`branch_role_covers_staff()`. Pasang migrasi dulu, baru edge function `admin-users` (memanggil `account_manager_role`).

Data saat aplikasi dibuka (migrasi `20261226042941`, dipasang di staging dan produksi 26 Desember 2026): aplikasi memakai `get_recent_app_data()`, yaitu isi
`get_all_app_data()` dengan transaksi, item transaksi, booking, dan riwayat stok hanya sejak awal bulan lalu
(`historyFrom`). Data lebih lama diambil `get_app_history(dari, sampai)` saat halaman memerlukannya: Riwayat
Transaksi, Booking (tab Riwayat/Semua), Laporan, Rekap Komisi, dan Export CSV. Halaman baru yang membaca keempat
data itu untuk tanggal lama harus memanggil `historyReady(dari)` di `app.js` dulu. Layanan populer, kunjungan
terakhir pelanggan, dan jumlah booking lama dihitung `app_history_summary()`; bila syarat transaksi yang terlihat di
`get_all_app_data` diubah, ubah juga di sana (`tests/limited_app_data_test.sql` gagal bila berbeda). Gaji, poin,
dan jumlah kunjungan sudah dihitung di database, jadi tidak terpengaruh. `get_all_app_data()` tetap mengirim
semuanya untuk aplikasi versi lama. Pasang migrasi dulu, baru aplikasinya; tanpa migrasi, aplikasi baru memuat semua data.

Pelanggan ganda (migrasi `20261223151252`): `save_customer` menolak nomor WhatsApp yang sudah dipakai
pelanggan aktif di toko yang sama (0812/62812/+62 812/812 dianggap sama; kurang dari 8 digit tidak
diperiksa) dan memulihkan pelanggan terarsip dengan nomor itu. Data ganda lama tidak diubah.
`merge_customers` (migrasi `20261223152404`, Owner/Manajer) menggabungkan pelanggan bernomor sama ke
data yang poinnya terbanyak: poin dan kunjungan dijumlahkan, transaksi dan booking dipindahkan, data
lainnya diarsipkan, rinciannya di `activity_logs` (`MERGE_CUSTOMERS`).

Komisi produk (migrasi `20261224011616`): `products.commission_type/commission_value`, 0 = tanpa komisi.
Penjual disimpan di `transaction_items.barber_id` item produk (bukan staf kasir). Di gaji menjadi
`product_commission`, di luar proteksi gaji dan target bonus.

Hapus Data Contoh (migrasi `20261224023410`): `clear_sample_data()` dibuang karena menghapus semua data
toko, bukan hanya data contoh.

Kasir (migrasi `20261224223401`): `pos_check_payload()` memeriksa harga, item, poin, booking, dan batas diskon
(`shop_settings.pos_discount_max_admin` / `pos_discount_max_barber`, persen, kosong = tanpa batas).
`transactions.client_ref` mencegah pembayaran yang dikirim ulang tercatat dua kali. `check_transaction()`
memeriksa tanpa menyimpan (dipakai sebelum QRIS tampil). Void mengembalikan poin, kunjungan, dan booking.

Stok per cabang (migrasi `20261226060000`, terpasang di staging dan produksi 26 Desember 2026): `product_stocks` menyimpan stok tiap
produk per cabang, `products.stock` = jumlah semua cabang. Setiap perubahan stok wajib lewat `stock_move()`, yang juga
mencatat `stock_logs.branch_id`; jangan mengubah `products.stock` langsung. Penjualan memakai stok cabang transaksi,
void kembali ke cabang asal. Owner mengubah dan memindahkan stok semua cabang (`transfer_product_stock`), staf lain
hanya cabang tugasnya. Stok lama masuk ke cabang
aktif tertua; di toko utama semuanya di Wonokoyo, sesuai pilihan Owner. Stok tak terbatas kini `products.is_unlimited`.

Hak akses (migrasi `20261224220304`): `role_modules()` menentukan modul yang berlaku per jabatan, setiap
penyimpanan memeriksa izin modulnya, dan `get_all_app_data` tidak mengirim data yang izinnya dicabut. Edge
function `admin-users` memakai aturan yang sama: manajer perlu izin `barbers`. Hak khusus seseorang dihapus
saat jabatannya diganti (trigger `profiles_role_changed`). Migrasi `20261224221229` dan
`20261224221643` hanya mengubah data: izin manajer dan barber toko Basic/Pro yang masih bawaan lama disamakan dengan bawaan toko baru.

Perbaikan gaji (migrasi `20261224105253`): pembayaran dikunci per staf dan wajib berbulan gaji; manajer
tidak bisa mencatat, menandai, atau mengubah gajinya sendiri (`payout_guard`). `barber_pay_rates` menyimpan
gaji pokok/proteksi/bonus per bulan berlaku (diisi trigger `barber_pay_history`; `0000-00` = nilai awal).
`barbers.start_month` kosong = ditebak dari aktivitas pertama (`barber_start_month`). Bon dipotong dari
gabungan cabang dan sisanya pindah ke bulan berikutnya, mulai bon bulan 2026-12.

Desain kartu member (migrasi `20261224014422`): `shop_settings.member_card` (JSON) dan `member_card_bg`
(gambar latar). Gambar latar sengaja tidak ikut `get_all_app_data`; diambil lewat `member_card_bg()`.

Absensi & uang harian (migrasi `20261216163954`): aturan per toko di `shop_settings` (kunci `att_*`,
bawaan mati), jadwal bulanan `barber_rosters` (shift/libur/sakit per tanggal, jam shift disalin saat
disimpan), riwayat koreksi jam `barber_shift_edits` (alasan wajib). `attendance_days` menghitung status
harian dari jadwal bulanan dan buka/tutup shift; uang harian masuk `payroll_calc`/`payroll_split`
sebagai `allowance` dan dicatat di `commission_payouts.allowance_amount`.

Gaji harian per staf (migrasi `20261227080000`, dipasang di staging dan produksi 27 Desember 2026): `barbers.daily_allowance` = nominal uang harian staf itu
(null = ikut `att_daily_allowance`, 0 = tidak dapat), ikut riwayat bulanan `barber_pay_rates`. Nominal yang
berlaku dibaca lewat `barber_daily_allowance(staf, bulan)`; nominal toko sendiri tidak punya riwayat.

Status shift di Kasir (migrasi `20261213143023`): `get_all_app_data` dan `get_live_updates` mengirim
`openShifts` (barber, cabang, jam buka shift yang sedang terbuka) untuk semua peran, tanpa modal kas,
lokasi, atau catatan; data shift lengkap tetap hanya untuk owner/manager dan pemilik shift.

Nomor WhatsApp cabang di booking (migrasi `20261213045523`): `public_booking_options` mengirim
`phone` tiap cabang; halaman booking memakai nomor cabang terpilih, lalu nomor toko, untuk tombol WhatsApp.

Jadwal booking mingguan (migrasi `20261213040559`): `barber_booking_schedules` per barber (hari buka,
jam, kuota/hari), terpisah dari jadwal kerja. Urutan di `barber_window`: slot tanggal khusus > jadwal
booking > jadwal kerja; barber tanpa jadwal booking tetap memakai perilaku lama (`booking_auto_open`).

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
