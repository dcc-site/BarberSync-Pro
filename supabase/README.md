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

Sidik jari produksi per 10 Desember 2026 (migrasi terakhir `20261210054759`, 52 migrasi). Semua
sama dengan hasil `verify.sh` kecuali `function`: di produksi dua baris komentar di `payroll_split`
tidak ada (logika sama). Staging identik dengan produksi untuk `function`.

```
column      246  87f719db5c1bca619359ad0c3ff9b087
constraint   89  58df6ea92d89ca86e473e0d43d7b3bf2
func_grant  101  2d134ca3f1f6e2b8a8f55df9b09e98c3
function    101  f7e3e0de0d2608bd96c267dd2acd82b2   (verify.sh: eb07532b44c8ce39101ed44872498aef)
index        51  78979440f45ff5c1960b12bfa1c5c8e4
policy       24  458c9d9bca7e70a433e2ad96e3b0c07a
rls          25  b4434f66dc3ef2c8cd0e10b1e451720a
table_grant 175  4d70c7c673933775905139d8cdf63a64
trigger       2  373ff6ce7d207fdca93283a14aa9c6e4
```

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

Catatan: data awal (`*_barbersync_seed_data.sql`) hanya contoh dan memakai
`on conflict do nothing`, sehingga aman di database yang sudah berisi.

## Edge Functions
- `functions/admin-users/` — membuat/mengubah/menghapus akun login staf (dipanggil dari
  menu pengguna di aplikasi). Kunci rahasia dibaca dari environment Supabase, tidak ada di kode.
  Batas toko ditegakkan di kode fungsi ini (fungsi memakai `service_role` yang melewati RLS).
- `functions/platform-tenants/` — mendaftarkan, menampilkan, dan menonaktifkan toko (tenant).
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
