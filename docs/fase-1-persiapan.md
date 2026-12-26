# Persiapan Fase 1: Fondasi Multi-Tenant

Status: **Fase 1 (langkah 1–7) terpasang di staging dan di produksi (10 Desember 2026).**
Rencana pemasangan ke produksi: `docs/fase-1-produksi.md`.

> Tenant kedua secara teknis sudah aman dibuat (data terpisah oleh RLS), tetapi cara membuatnya
> beserta pengaturan awal (nama toko, hak akses) belum disiapkan. Lihat `docs/fase-1-produksi.md`.

## Ringkasan untuk pemilik

- Aplikasi sekarang dibuat untuk **satu bisnis**. Semua data (pelanggan, transaksi, barber,
  cabang) tercampur dalam satu wadah.
- Fase 1 menambahkan **"tenant"**: wadah terpisah untuk tiap bisnis barbershop. Toko Anda
  sekarang menjadi tenant pertama, dan datanya dipindahkan ke wadah itu.
- Pekerjaan ini menyentuh **22 dari 23 tabel**, **87 dari 94 fungsi database**, satu edge function,
  dan halaman booking.
- Semua dikerjakan di staging dulu. Produksi baru diubah setelah tes lulus, dan aplikasi
  tetap bisa dipakai selama proses.

## Istilah

| Istilah | Arti |
|---|---|
| Tenant | Satu bisnis barbershop yang berlangganan. Punya pemilik, cabang, staf, dan datanya sendiri. |
| Cabang | Lokasi fisik di dalam satu tenant (tabel `branches`, sudah ada). |
| User | Akun login staf. Satu user milik tepat satu tenant. |
| Role | `owner`, `admin`, `manager`, `cashier`, `barber`. Berlaku di dalam tenant masing-masing. |

## Keputusan arsitektur

1. **Satu database bersama**, setiap baris data diberi kolom `tenant_id`.
   Database terpisah per tenant ditolak karena biaya dan beban operasionalnya.
2. **Isolasi ditegakkan oleh database (Row Level Security)**, bukan filter manual di tiap
   fungsi. *(Diubah 10 Desember 2026; rencana awal adalah filter manual di ~80 fungsi.)*
   Aplikasi mengakses data lewat fungsi `security definer`. Dulu fungsi itu dimiliki
   `postgres`, yang melewati RLS. Kini semua fungsi dimiliki role `barbersync_app` (tanpa
   BYPASSRLS), dan tiap tabel punya policy `tenant_id = app_tenant_id()`. Alasan: filter
   manual yang terlewat membocorkan data tanpa ketahuan; dengan RLS, kesalahan muncul
   sebagai error yang terlihat. Tabel tetap tertutup untuk akses langsung dari browser.
3. **Satu user milik satu tenant.** User yang bekerja di beberapa tenant ditunda.
4. **Tenant diketahui dari akun yang login**, bukan dari parameter yang dikirim browser.
   Browser tidak boleh bisa memilih tenant lain.
5. **Booking publik memakai slug toko** (contoh `/booking?toko=nama-toko`), karena
   pengunjung tidak login.

## Temuan dari kode

- **ID data aman dari bentrok.** `gen_id()` memakai waktu + angka acak, jadi ID dari
  tenant berbeda tidak akan sama.
- **Kunci yang harus dipecah per tenant:**
  - `shop_settings.key` (primary key) → menjadi `(tenant_id, key)`.
  - `permissions.role` (primary key) → menjadi `(tenant_id, role)`.
  - `transactions.invoice_no` (unique) → menjadi unik per tenant.
  - `profiles.email` (unique) tetap unik global, karena satu email = satu akun login.
- **Service worker memakai jaringan dulu** (`sw.js`), cache hanya cadangan. Risiko
  perangkat memakai kode lama kecil, tetapi versi cache tetap dinaikkan saat rilis.
- **`get_all_app_data()` memuat seluruh isi tabel.** Wajib difilter tenant di Fase 1.
  Pembatasan per halaman ditunda ke fase berikutnya (dikerjakan 26 Desember 2026, lihat
  "Data saat aplikasi dibuka" di `supabase/README.md`).
- **`clear_sample_data()` berbahaya** di lingkungan multi-tenant. Harus dibatasi ke
  tenant pemanggil, atau dihapus.

## Inventaris tabel (23)

22 tabel berikut mendapat kolom `tenant_id`:

`activity_logs`, `appointments`, `barber_schedules`, `barber_shifts`, `barber_slot_days`,
`barber_time_off`, `barbers`, `branches`, `commission_payouts`, `customers`,
`employee_advances`, `expenses`, `payroll_protection`, `permissions`, `products`,
`profiles`, `services`, `shop_settings`, `stock_logs`, `transaction_items`,
`transactions`, `user_permissions`

Tidak diberi `tenant_id`: `booking_rate_log` (pembatas jumlah booking per alamat IP, tidak berisi data toko).

Ditambah tabel baru: `tenants` (langkah 1).

## Inventaris fungsi

### A. Tidak perlu diubah (utilitas murni)
`now_wib`, `today_wib`, `to_min`, `gen_id`, `norm_phone`, `qris_crc16`, `request_client_ip`.
(`_wb_patch` hanya alat bantu migrasi dan sudah dihapus, jadi tidak dihitung.)

### B. Inti akses (diubah pertama, semua fungsi lain bergantung padanya)
`app_assert`, `get_my_profile`, `has_module`, `require_module`, `require_any_module`,
`my_branch`, `my_work_branch`, `advance_can_manage`, `log_activity`.
Rencana: tambah `current_tenant_id()` yang membaca tenant dari profil user yang login.

### C. Pemuatan data
`get_all_app_data`, `get_live_updates`.

### D. Booking publik (tanpa login, perlu slug toko)
`public_barber_slots`, `public_booking_options`, `public_create_booking`,
`public_day_barbers`, `public_slot_info`, `public_taken_slots`.

### E. Simpan, ubah, hapus data
`save_*` (16 fungsi), `delete_*` (11 fungsi), `create_transaction`, `void_transaction`,
`create_commission_payout`, `mark_payout_paid`, `adjust_product_stock`,
`update_appointment_status`, `update_barber_status`, `reset_user_permissions`,
`set_employee_advance_repaid`, `set_payroll_protection`, `set_shift_required`,
`request_employee_advance`, `review_employee_advance`, `cancel_employee_advance_request`,
`list_employee_advances`, `clear_sample_data`.

### F. Jadwal, slot, shift, payroll
`barber_available`, `barber_booking_open`, `barber_branch_on`, `barber_can_take`,
`barber_day_quota`, `barber_slot_aligned`, `barber_slot_list`, `barber_slot_step`,
`barber_window`, `staff_barber_slots`, `move_open_shift_to_schedule`, `open_shift_id`,
`shift_*` (10 fungsi), `payroll_calc`, `payroll_rows`, `payroll_split`.

### G. Trigger
`appointments_set_branch`, `appointments_set_price`.

### H. Di luar database
- Edge function `supabase/functions/admin-users/`: membuat akun staf. Harus memastikan
  staf baru masuk ke tenant pembuatnya, dan hanya owner tenant itu yang boleh.
- `barbersync-v2/js/booking.js`: membaca slug toko dari URL.

## Urutan migrasi (bertahap, aplikasi tetap jalan)

Setiap langkah adalah migrasi terpisah, diuji di staging, lalu produksi.

1. **Tambah tabel `tenants`** dan buat satu tenant untuk toko yang ada.
   Migrasi: `20261209233308_tenants.sql`, tes: `tenants_test.sql`. **Staging: terpasang.**
2. **Tambah kolom `tenant_id`** (wajib, bawaan `TNT-UTAMA`) di 22 tabel.
   Migrasi: `20261209233456_tenant_id_columns.sql`, tes: `tenant_id_columns_test.sql`.
   **Staging: terpasang.**
   Kolom diisi lewat nilai bawaan, bukan `UPDATE`, karena trigger `appointments_set_price`
   menghitung ulang harga booking setiap kali barisnya diubah. Di staging, sidik data
   booking (harga, durasi, cabang) dan jumlah baris semua tabel sama sebelum dan sesudah.
   Karena kolom bisa langsung diwajibkan, bagian "not null" dari langkah 4 sudah selesai.
3. **Ganti nilai bawaan `tenant_id`** menjadi `coalesce(current_tenant_id(), default_tenant_id())`:
   tenant dari profil user yang login, atau toko utama bila tidak login (booking publik,
   edge function `admin-users`). Migrasi: `20261210001109_tenant_id_default_from_login.sql`,
   tes: `tenant_id_default_test.sql`. **Staging: terpasang.** Uji coba yang dibatalkan di
   staging membuktikan cabang dari owner tenant B masuk tenant B dan data tanpa login masuk
   toko utama. Kedua fungsi baru tidak bisa dipanggil langsung dari browser.
   Catatan: tiruan `auth.uid()` di `verify/supabase_stub.sql` diperbaiki agar sama dengan
   versi asli Supabase (klaim kosong = tidak login), karena booking publik kini memanggilnya.
4. **Pecah kunci unik per tenant**: `shop_settings` (`tenant_id, key`), `permissions`
   (`tenant_id, role`), `transactions` (`tenant_id, invoice_no`). Migrasi:
   `20261210002526_tenant_unique_keys.sql`, tes: `tenant_unique_keys_test.sql`.
   **Staging: terpasang.** Fungsi yang ikut diubah:
   - `save_shop_settings`: `on conflict (tenant_id, key)`.
   - `save_permissions`: dulu menghapus **seluruh** tabel `permissions` sebelum menyimpan;
     kini hanya baris tenant pemanggil. Tanpa perbaikan ini, owner satu toko akan menghapus
     hak akses semua toko lain.
   - `create_transaction`: nomor urut invoice harian dihitung per tenant (tiap toko mulai 0001).
   Di staging, isi pengaturan, hak akses, dan transaksi identik sebelum dan sesudah; uji
   coba yang dibatalkan membuktikan simpan pengaturan/hak akses tenant B tidak mengubah toko
   utama. Migrasi berikutnya yang menulis `shop_settings`/`permissions` harus memakai kunci baru.
   Catatan: penomoran invoice berbasis `count(*)` bisa bentrok bila dua kasir menyimpan
   bersamaan (sudah ada sebelum Fase 1); kunci unik menolak yang kedua, tidak menimpanya.
5. **Isolasi data antar tenant.**
   - **Bagian 1 — RLS untuk semua fungsi.** Migrasi: `20261210003347_tenant_rls_isolation.sql`,
     tes: `tenant_isolation_test.sql`. **Staging: terpasang.**
     Role `barbersync_app` memiliki 94 fungsi; `current_tenant_id`, `default_tenant_id`,
     `app_tenant_id` tetap milik `postgres`. 22 tabel punya policy `tenant_isolation`.
     `barbersync_app` mewarisi `authenticated` hanya untuk `auth.uid()` (postgres tidak
     berwenang memberi akses schema `auth`). `app_assert` menolak tenant nonaktif.
     Bukti di staging: hasil `get_all_app_data`, `get_my_profile`, `public_booking_options`,
     dan `get_live_updates` identik sebelum dan sesudah. Uji coba yang dibatalkan (sebagai
     role `authenticated`/`anon`, seperti aplikasi): owner tenant B melihat 0 baris toko
     utama, gagal mengubah cabang toko utama, dan tenant nonaktif ditolak. Catatan
     "RLS aktif tanpa policy" di Supabase Advisor hilang.
   - **Bagian 2 — rujukan lintas tenant.** Migrasi: `20261210004126_tenant_composite_fks.sql`,
     tes: `tenant_composite_fks_test.sql`. **Staging: terpasang.**
     Pemeriksaan foreign key PostgreSQL tidak melewati RLS, jadi tenant B bisa menyimpan ID
     milik toko lain. Ke-13 foreign key kini memakai `(tenant_id, id)`; aturan hapus tetap
     sama (`set null (kolom)` tidak mengosongkan `tenant_id`, `cascade` tetap cascade). Tes
     menolak foreign key baru yang tidak diawali `tenant_id`.
     Bukti di staging: hasil fungsi aplikasi identik sebelum dan sesudah. Uji coba yang
     dibatalkan lewat `save_barber` sebagai owner tenant B: cabang toko utama ditolak (tidak
     terlihat), akun user toko utama ditolak oleh foreign key baru (sebelumnya diterima).
     **Sisa yang diketahui:** banyak rujukan adalah kolom teks biasa tanpa foreign key
     (mis. `appointments.barber_id`, `transaction_items.barber_id`/`item_id`,
     `transactions.customer_id`, `stock_logs.product_id`). Fungsi membaca rujukan itu lewat
     RLS, jadi ID toko lain tidak menampilkan data apa pun, tetapi bisa tersimpan sebagai
     rujukan yatim. Menambah foreign key untuk kolom-kolom ini bisa dilakukan setelah Fase 1.
6. **Booking publik per toko.** Link: `/booking?toko=<slug>`. Migrasi:
   `20261210004633_tenant_public_booking_slug.sql`, tes: `tenant_public_booking_test.sql`.
   **Staging: terpasang.** `booking.js` mengirim slug lewat header `X-Barbersync-Toko`;
   `app_tenant_id()` memakainya **hanya bila tidak ada user login** (staf yang login tetap
   terkunci ke tokonya). Keenam fungsi `public_*` tidak diubah. Tanpa header -> toko utama
   (link lama tetap jalan); slug tidak dikenal/toko nonaktif -> tidak ada data dan
   penyimpanan ditolak. Nilai bawaan `tenant_id` di 22 tabel kini `app_tenant_id()`.
   Fungsi baru `public_tenant_info()` dipakai `booking.js` untuk menampilkan
   "Toko tidak ditemukan". Hanya 6 fungsi `public_*` + `public_tenant_info` yang bisa
   dipanggil tanpa login. CORS Supabase mengizinkan header ini (diuji dengan preflight).
   Bukti di staging lewat HTTP: tanpa header dan dengan slug `utama` hasilnya identik dengan
   sebelum migrasi; slug tidak dikenal -> 0 cabang/layanan. Uji coba yang dibatalkan sebagai
   `anon`: booking lewat slug tenant B tercatat di tenant B (booking dan pelanggan), booking
   ke barber toko utama lewat slug B ditolak.
   **Catatan untuk pembuatan tenant baru:** isi `shop_settings.shop_name` tenant baru,
   karena `public_booking_options` memakai nama bawaan "BarberSync Pro" bila kosong.
7. **Edge function `admin-users`.** **Staging: terpasang (versi 2, `verify_jwt` tetap aktif).**
   Fungsi ini memakai `service_role` yang melewati RLS, jadi batas toko ditegakkan di kode:
   - akun staf baru masuk tenant pemanggil (sebelumnya selalu tenant default);
   - ubah/hapus akun hanya untuk profil di tenant yang sama; akun toko lain dijawab 404
     "tidak ditemukan". **Sebelumnya hapus akun menerima ID akun mana pun**, sehingga owner
     satu toko bisa menghapus atau mengganti password akun login toko lain;
   - pemanggil dari tenant nonaktif ditolak (403).
   Diuji dengan akun login sungguhan di staging (dibuat sementara, lalu dihapus): owner tenant
   B membuat, mengubah, dan menghapus stafnya sendiri; ubah dan hapus akun "umpan" di toko
   utama ditolak 404 dan sidik akun umpan (password, email, nama, role) tidak berubah; setelah
   tenant B dinonaktifkan, `admin-users` (403) dan `get_all_app_data` lewat HTTP ditolak.
   Kode diperiksa dengan `deno check`.

Langkah 1–4 tidak mengubah perilaku aplikasi. Langkah 5–7 baru mengubah perilaku, dan
untuk toko yang ada hasilnya harus sama persis dengan sekarang.

## Tes yang wajib ada sebelum produksi

Ditulis di `supabase/tests/`, mengikuti gaya tes yang sudah ada:

- User tenant A tidak bisa membaca data tenant B lewat fungsi mana pun.
- User tenant A tidak bisa mengubah atau menghapus data tenant B, meskipun tahu ID-nya.
- `get_all_app_data` hanya mengembalikan data tenant sendiri.
- Booking publik dengan slug A hanya melihat barber dan slot tenant A.
- Data baru yang dibuat tanpa menyebut tenant masuk ke tenant user yang login.
- Semua tes lama tetap lulus.

## Sudah diputuskan (9 Desember 2026)

- **Alamat toko memakai path**: `barbersync-pro.pages.dev/t/<slug>` (booking:
  `/booking?toko=<slug>`). Tanpa biaya domain; subdomain bisa ditambah nanti.
- **Tenant baru dibuat manual oleh pengelola platform** selama masa pilot. Pendaftaran
  mandiri ditunda ke Fase 2.
- Toko yang ada menjadi tenant `TNT-UTAMA` dengan slug `utama` (bisa diganti nanti).

## Belum diputuskan

- Batas paket (jumlah cabang, staf) dan pembayaran. Ini Fase 4, tidak memengaruhi Fase 1.
