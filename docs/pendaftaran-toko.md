# Pendaftaran Toko Baru (Tenant)

Status: **terpasang di staging dan di produksi (10 Desember 2026), termasuk halaman Kelola Toko
dan akun khusus pengelola milik pemilik.**

## Ringkasan untuk pemilik

- Pengelola platform (awalnya hanya Anda) bisa mendaftarkan barbershop baru. Cukup isi alamat
  toko (mis. `barber-jaya`), nama toko, serta nama, email, dan password awal Owner.
- Toko baru langsung siap dipakai:
  - akun login Owner;
  - pengaturan toko (nama, alamat, telepon, struk, poin loyalti, komisi minimum, wajib shift);
  - hak akses tiap peran, sama seperti bawaan toko Anda;
  - satu cabang "Cabang Utama".
- Setelah login, Owner baru menambah layanan, produk, barber, dan stafnya sendiri.
- Link booking toko baru: `/t/<alamat-toko>`, misalnya `https://barbersync-pro.pages.dev/t/barber-jaya`.
  Link ini diteruskan ke `/booking?toko=<alamat-toko>`, dan link panjang itu tetap berlaku.
- Tombol **Link Pelanggan** di halaman Booking menyalin link pendek milik toko yang sedang masuk.
  Sebelumnya tombol ini selalu menyalin link toko utama.
- Toko bisa dinonaktifkan, misalnya bila langganan berhenti. Seluruh stafnya langsung tidak bisa
  membuka aplikasi, dan datanya tetap tersimpan. Toko bisa diaktifkan lagi kapan saja. Toko utama
  tidak bisa dinonaktifkan.

## Bagian teknis

| Bagian | Isi |
|---|---|
| Migrasi `20261210013700_tenant_onboarding.sql` | Tabel `platform_admins`; fungsi `platform_create_tenant(payload)`, `platform_set_tenant_status(id, status)`, `platform_list_tenants()`. Fungsi milik `postgres` (menulis ke tenant lain); EXECUTE hanya `service_role`. |
| Edge function `platform-tenants` | Aksi `list`, `create`, `set_status`. Hanya untuk akun di `platform_admins` (lainnya 403, tanpa login 401). `create` membuat akun login Owner lewat Auth Admin API lalu memanggil `platform_create_tenant`; bila gagal, akun login dihapus lagi. |
| Tes `tests/tenant_onboarding_test.sql` | Isi awal lengkap; Owner baru hanya melihat tokonya; booking per slug; 8 jenis input salah ditolak tanpa sisa data; nonaktif/aktif; daftar toko; fungsi platform tidak bisa dipanggil `anon`/`authenticated`. |

Aturan alamat toko: huruf kecil, angka, dan tanda minus, 3–40 karakter. Tidak boleh sudah
dipakai, dan tidak boleh kata cadangan (`admin`, `api`, `app`, `booking`, `login`, `platform`,
`staging`, `www`, `barbersync`, `demo`, `test`).

Menambah pengelola platform (SQL Editor, produksi hanya dengan persetujuan pemilik):

```sql
insert into platform_admins(user_id, note)
select id, 'pemilik BarberSync' from auth.users where email = '<email akun Anda>';
```

## Hasil uji di staging (10 Desember 2026, lewat HTTP dengan akun sementara)

1. Owner biasa memanggil `platform-tenants`: 403. Tanpa login: 401.
2. Pengelola platform: `list` 200. `create` toko `uji-toko-baru` 200.
3. Ditolak 400 dan tidak ada akun login yang tertinggal: alamat sama, alamat cadangan, email yang sudah dipakai.
4. Owner baru bisa login. Datanya: 1 cabang ("Cabang Utama"), 4 hak akses, 0 layanan, nama toko benar.
5. Owner baru membuat staf lewat `admin-users`: staf masuk toko baru.
6. Booking dengan header slug toko baru mengenali tokonya.
7. Toko dinonaktifkan: Owner baru ditolak dengan pesan "Akses toko ini sedang dinonaktifkan…".
   Diaktifkan lagi: Owner bisa masuk. Toko utama tidak bisa dinonaktifkan.
8. Data toko utama tidak berubah dan tidak terlihat oleh toko baru, begitu juga sebaliknya.

Semua akun dan data uji sudah dihapus. Staging kembali seperti semula.

## Halaman Kelola Toko

Menu **Platform > Kelola Toko** muncul hanya untuk akun yang terdaftar di `platform_admins`.
Aplikasi menanyakannya lewat aksi `whoami` di edge function `platform-tenants`; Owner toko lain
tidak melihat menu ini, dan membuka halamannya secara paksa pun ditolak.

Isi halaman:

- daftar semua toko: nama, alamat booking (bisa diklik), Owner, jumlah cabang, staf, transaksi
  30 hari, dan status;
- tombol **Daftarkan Toko Baru**: alamat booking terisi otomatis dari nama toko. Setelah berhasil,
  muncul info login dan link booking untuk dikirim ke Owner baru;
- tombol **Nonaktifkan / Aktifkan** dengan konfirmasi. Toko utama tidak punya tombol ini.

Uji di preview staging (Playwright, akun sementara):

1. Owner biasa tidak melihat menu Kelola Toko dan tidak bisa membukanya.
2. Pengelola platform melihat menu dan daftar toko.
3. Mendaftarkan toko lewat formulir berhasil, dan info login tampil.
4. Alamat toko yang sudah dipakai ditolak dengan pesan yang jelas.
5. Setelah dinonaktifkan, Owner toko itu tidak bisa masuk. Setelah diaktifkan lagi, ia bisa masuk
   dan hanya melihat tokonya sendiri, tanpa menu Kelola Toko.
6. Tampilan HP rapi (tabel berubah menjadi kartu). Tidak ada error di konsol.

Semua akun dan data uji sudah dihapus lagi.

## Akun khusus pengelola platform

Sebaiknya Kelola Toko dibuka dengan **akun khusus**, bukan akun Owner toko:

- akun ini tidak terdaftar di toko mana pun, jadi tidak bisa melihat data toko siapa pun
  (transaksi, pelanggan, dan lain-lain). Semua fungsi data menolaknya;
- setelah masuk, akun ini langsung dibawa ke Kelola Toko dan hanya melihat menu itu. Tombol Kasir
  Baru, lonceng, dan tanggal disembunyikan. Tombol Sinkronkan memuat ulang daftar toko;
- akun yang bukan pengelola dan tidak punya toko tetap ditolak saat masuk, sama seperti sebelumnya;
- akun Owner yang juga terdaftar di `platform_admins` tetap bisa memakai Kelola Toko dari akunnya
  sendiri, tetapi cara ini tidak dianjurkan.

Cara membuatnya (password tidak pernah melewati chat):

1. Pemilik membuat akun di Supabase Dashboard > Authentication > Users > Add user > Create new
   user: isi email dan password, centang *Auto Confirm User*.
2. Daftarkan akun itu sebagai pengelola (SQL Editor):

   ```sql
   insert into platform_admins (user_id, note)
   select id, 'akun khusus pengelola' from auth.users where email = '<email akun khusus>';
   ```

   Jangan buatkan baris `profiles` untuk akun ini.

Uji di preview staging: akun khusus masuk langsung ke Kelola Toko dengan menu hanya Kelola Toko,
data toko kosong, membuka Kasir ditolak, pendaftaran toko berhasil, sesi bertahan saat halaman
dimuat ulang, dan keluar berjalan normal. Owner biasa tidak berubah. Akun tanpa toko yang bukan
pengelola tetap ditolak. Tampilan HP rapi. Semua akun dan data uji sudah dihapus.

## Pemasangan di produksi (10 Desember 2026)

1. Migrasi `20261210013700_tenant_onboarding` dijalankan dalam satu transaksi dengan pemeriksaan
   md5 (`ec23f089…`), lalu dicatat dengan versi yang sama dengan repo (total 50 migrasi).
   - Fungsi `platform_*` dimiliki postgres dan hanya bisa dipanggil service_role.
   - `platform_admins` tertutup untuk pengguna aplikasi.
   - Data tidak berubah: 129 transaksi, 51 pelanggan, 4 profil.
2. Edge function `platform-tenants` versi 1. Kodenya sama persis dengan staging (ezbr `f5bd3058…`).
   Tanpa login ditolak 401, dan RPC `platform_list_tenants` langsung dari internet ditolak.
3. Tampilan aplikasi lewat PR #44 (merge `7e017df`), live di Cloudflare sekitar 20 detik kemudian.
   - Halaman login, link booking lama, dan `?toko=utama` normal.
   - Tidak ada error JavaScript.

4. Akun khusus pengelola: dibuat pemilik di Supabase Dashboard, lalu didaftarkan ke
   `platform_admins` (1 pengelola, tanpa profil toko).
5. Pemilik mencoba masuk dengan akun khusus di produksi: berhasil, dinyatakan aman.
6. Link booking pendek `/t/<alamat-toko>` dan perbaikan tombol Link Pelanggan dipasang lewat
   PR #45 (merge `6eb8d05`).
   - `/t/utama` (dengan atau tanpa `/` di akhir) diteruskan ke booking toko utama.
   - Toko yang tidak ada menampilkan pesan "tidak ditemukan", dan link lama `/booking` tetap normal.
   - Tidak ada error JavaScript.
