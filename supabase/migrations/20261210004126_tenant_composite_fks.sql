-- Multi-tenant, langkah 5 bagian 2: rujukan antar tabel tidak boleh lintas tenant.
-- Lihat docs/fase-1-persiapan.md.
--
-- Pemeriksaan foreign key PostgreSQL tidak melewati RLS. Tanpa perubahan ini, tenant B bisa
-- menyimpan ID milik toko lain (mis. branch_id cabang toko utama), lalu:
-- * hapus data induk di toko lain ikut menghapus/mengosongkan data tenant B (cascade), atau
--   gagal karena dirujuk data yang tidak terlihat;
-- * tenant B bisa menebak apakah sebuah ID ada di toko lain dari berhasil/gagalnya simpan.
-- Setiap foreign key kini memakai pasangan (tenant_id, id), jadi rujukan harus ke induk di
-- tenant yang sama. Aturan hapus tetap sama:
-- * "set null" hanya mengosongkan kolom rujukannya, tenant_id tidak ikut kosong
--   (ON DELETE SET NULL (kolom), PostgreSQL 15+).
-- * "cascade" tetap cascade.
-- Nama constraint dipertahankan.

alter table branches add constraint branches_tenant_id_id_key unique (tenant_id, id);
alter table barbers  add constraint barbers_tenant_id_id_key  unique (tenant_id, id);
alter table profiles add constraint profiles_tenant_id_id_key unique (tenant_id, id);

-- rujukan ke cabang (hapus cabang -> kolom branch_id dikosongkan)
alter table appointments drop constraint appointments_branch_id_fkey,
  add constraint appointments_branch_id_fkey foreign key (tenant_id, branch_id)
  references branches(tenant_id, id) on delete set null (branch_id);
alter table barber_schedules drop constraint barber_schedules_branch_id_fkey,
  add constraint barber_schedules_branch_id_fkey foreign key (tenant_id, branch_id)
  references branches(tenant_id, id) on delete set null (branch_id);
alter table barber_shifts drop constraint barber_shifts_branch_id_fkey,
  add constraint barber_shifts_branch_id_fkey foreign key (tenant_id, branch_id)
  references branches(tenant_id, id) on delete set null (branch_id);
alter table barbers drop constraint barbers_branch_id_fkey,
  add constraint barbers_branch_id_fkey foreign key (tenant_id, branch_id)
  references branches(tenant_id, id) on delete set null (branch_id);
alter table commission_payouts drop constraint commission_payouts_branch_id_fkey,
  add constraint commission_payouts_branch_id_fkey foreign key (tenant_id, branch_id)
  references branches(tenant_id, id) on delete set null (branch_id);
alter table employee_advances drop constraint employee_advances_branch_id_fkey,
  add constraint employee_advances_branch_id_fkey foreign key (tenant_id, branch_id)
  references branches(tenant_id, id) on delete set null (branch_id);
alter table expenses drop constraint expenses_branch_id_fkey,
  add constraint expenses_branch_id_fkey foreign key (tenant_id, branch_id)
  references branches(tenant_id, id) on delete set null (branch_id);
alter table transactions drop constraint transactions_branch_id_fkey,
  add constraint transactions_branch_id_fkey foreign key (tenant_id, branch_id)
  references branches(tenant_id, id) on delete set null (branch_id);

-- rujukan ke barber (hapus barber -> datanya ikut terhapus)
alter table barber_shifts drop constraint barber_shifts_barber_id_fkey,
  add constraint barber_shifts_barber_id_fkey foreign key (tenant_id, barber_id)
  references barbers(tenant_id, id) on delete cascade;
alter table employee_advances drop constraint employee_advances_barber_id_fkey,
  add constraint employee_advances_barber_id_fkey foreign key (tenant_id, barber_id)
  references barbers(tenant_id, id) on delete cascade;
alter table payroll_protection drop constraint payroll_protection_barber_id_fkey,
  add constraint payroll_protection_barber_id_fkey foreign key (tenant_id, barber_id)
  references barbers(tenant_id, id) on delete cascade;

-- rujukan ke profil user
alter table barbers drop constraint barbers_user_id_fkey,
  add constraint barbers_user_id_fkey foreign key (tenant_id, user_id)
  references profiles(tenant_id, id) on delete set null (user_id);
alter table user_permissions drop constraint user_permissions_user_id_fkey,
  add constraint user_permissions_user_id_fkey foreign key (tenant_id, user_id)
  references profiles(tenant_id, id) on delete cascade;
