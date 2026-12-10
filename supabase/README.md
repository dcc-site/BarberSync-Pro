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

Sidik jari produksi per 10 Desember 2026 (setelah Fase 1, migrasi `20261210004633`). Semua sama
dengan hasil `verify.sh` kecuali `function`: di produksi dua baris komentar di `payroll_split`
tidak ada (logika sama).

```
column      241  97eae7924f1822ef049df73c0014d195
constraint   74  0b446062f3e8bc64c9c34bf11d67f3c7
func_grant   98  9c49fcddbfcda418ee965b09d1c23cb5
function     98  9d230149306ab7293a9fa60b07d2f5a6
index        46  3bb1d9cae518960af9e5bffb083dd331
policy       24  458c9d9bca7e70a433e2ad96e3b0c07a
rls          24  30fe725ca54c6311d18fd6b33767da43
table_grant 168  ef3718813a56e23c14e0f9fff496f3e2
trigger       2  373ff6ce7d207fdca93283a14aa9c6e4
```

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
