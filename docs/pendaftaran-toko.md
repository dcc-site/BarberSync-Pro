# Pendaftaran Toko Baru (Tenant)

Status: **terpasang dan lulus uji di staging (10 Desember 2026); belum di produksi.** Tampilan
di aplikasi belum dibuat.

## Ringkasan untuk pemilik

- Pengelola platform (awalnya hanya Anda) bisa mendaftarkan barbershop baru. Cukup isi alamat
  toko (mis. `barber-jaya`), nama toko, serta nama, email, dan password awal Owner.
- Toko baru langsung siap dipakai:
  - akun login Owner;
  - pengaturan toko (nama, alamat, telepon, struk, poin loyalti, komisi minimum, wajib shift);
  - hak akses tiap peran, sama seperti bawaan toko Anda;
  - satu cabang "Cabang Utama".
- Setelah login, Owner baru menambah layanan, produk, barber, dan stafnya sendiri.
- Link booking toko baru: `/booking?toko=<alamat-toko>`.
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

## Belum dikerjakan

- Halaman "Kelola Toko" di aplikasi untuk pengelola platform, agar tidak perlu memanggil fungsi
  server secara manual.
- Pemasangan ke produksi, termasuk mendaftarkan akun Anda sebagai pengelola platform.
