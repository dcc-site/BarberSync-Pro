-- Fase 1: MUNDUR ke keadaan sebelum Fase 1, memakai cadangan di schema cadangan_fase1
-- yang dibuat oleh naskah pasang. Dikirim sebagai satu kiriman SQL (semua atau tidak sama
-- sekali). Data yang ditulis aplikasi setelah Fase 1 terpasang tetap ada; yang dibuang hanya
-- kolom tenant_id, tabel tenants, policy, role barbersync_app, dan fungsi baru.
--
-- Baris pertama menentukan mode: 'latihan' (selalu dibatalkan di akhir) atau 'mundur'.
select set_config('fase1.mode', 'latihan', true);

set local lock_timeout = '10s';
set local statement_timeout = '120s';

create function pg_temp.fase1_tabel_toko() returns text[] language sql immutable as $f$
  select array['activity_logs', 'appointments', 'barber_schedules', 'barber_shifts',
    'barber_slot_days', 'barber_time_off', 'barbers', 'branches', 'commission_payouts',
    'customers', 'employee_advances', 'expenses', 'payroll_protection', 'permissions',
    'products', 'profiles', 'services', 'shop_settings', 'stock_logs', 'transaction_items',
    'transactions', 'user_permissions']
$f$;

do $$
declare t text; n int;
begin
  if current_setting('fase1.mode') not in ('latihan', 'mundur') then
    raise exception 'BATAL: mode harus latihan atau mundur';
  end if;
  if to_regclass('cadangan_fase1.fungsi') is null then
    raise exception 'BATAL: cadangan_fase1 tidak ada';
  end if;
  if to_regclass('public.tenants') is null then
    raise exception 'BATAL: Fase 1 tidak terpasang';
  end if;
  if (select count(*) from public.tenants) <> 1 then
    raise exception 'BATAL: sudah ada lebih dari satu tenant; mundur akan mencampur data toko';
  end if;
  foreach t in array pg_temp.fase1_tabel_toko() loop
    execute format('select count(*) from public.%I where tenant_id <> ''TNT-UTAMA''', t) into n;
    if n > 0 then raise exception 'BATAL: % baris di % milik tenant lain', n, t; end if;
  end loop;
end $$;

lock table activity_logs, appointments, barber_schedules, barber_shifts, barber_slot_days,
  barber_time_off, barbers, branches, booking_rate_log, commission_payouts, customers,
  employee_advances, expenses, payroll_protection, permissions, products, profiles,
  services, shop_settings, stock_logs, transaction_items, transactions, user_permissions
  in access exclusive mode;

do $$
declare r record; t text;
begin
  -- 1. Policy baru
  for r in select tablename, policyname from pg_policies p where schemaname = 'public'
           and not exists (select 1 from cadangan_fase1.kebijakan k
                           where k.tabel = p.tablename and k.nama = p.policyname) loop
    execute format('drop policy %I on public.%I', r.policyname, r.tablename);
  end loop;

  -- 2. Kolom tenant_id (ikut membuang default, foreign key, dan kunci yang memakainya)
  foreach t in array pg_temp.fase1_tabel_toko() loop
    execute format('alter table public.%I drop column tenant_id cascade', t);
  end loop;

  -- 3. Constraint lama yang hilang dipasang lagi (kunci utama dan unik dulu)
  for r in select b.* from cadangan_fase1.batasan b
           where not exists (select 1 from pg_constraint c
                             where c.conrelid = b.tabel::regclass and c.conname = b.nama)
           order by case b.jenis when 'p' then 1 when 'u' then 2 when 'f' then 4 else 3 end, b.tabel, b.nama loop
    execute format('alter table %s add constraint %I %s', r.tabel, r.nama, r.def);
  end loop;
  -- Constraint baru yang tidak memakai tenant_id (seharusnya tidak ada)
  for r in select c.conrelid::regclass::text tabel, c.conname from pg_constraint c
           where c.connamespace = 'public'::regnamespace and c.conrelid <> 0
             and c.conrelid::regclass::text <> 'tenants'
             and not exists (select 1 from cadangan_fase1.batasan b
                             where b.tabel = c.conrelid::regclass::text and b.nama = c.conname) loop
    execute format('alter table %s drop constraint %I', r.tabel, r.conname);
  end loop;

  -- 4. Fungsi lama: isi, pemilik, dan hak akses
  for r in select * from cadangan_fase1.fungsi loop
    execute r.def;
    execute format('alter function %s owner to %I', r.sig, r.pemilik);
  end loop;
  -- 5. Fungsi baru
  for r in select p.oid::regprocedure::text sig from pg_proc p
           where p.pronamespace = 'public'::regnamespace
             and not exists (select 1 from cadangan_fase1.fungsi f where f.sig = p.oid::regprocedure::text) loop
    execute format('drop function %s', r.sig);
  end loop;

  -- 6. Tabel tenants dan role barbersync_app
  drop table public.tenants;
  reassign owned by barbersync_app to postgres;
  drop owned by barbersync_app;
  drop role barbersync_app;

  -- 7. Status RLS
  for r in select * from cadangan_fase1.rls loop
    execute format('alter table public.%I %s row level security', r.tabel,
                   case when r.aktif then 'enable' else 'disable' end);
    execute format('alter table public.%I %s row level security', r.tabel,
                   case when r.paksa then 'force' else 'no force' end);
  end loop;

  -- 8. Riwayat migrasi
  delete from supabase_migrations.schema_migrations where version in
    ('20261209233308', '20261209233456', '20261210001109', '20261210002526',
     '20261210003347', '20261210004126', '20261210004633');
end $$;

-- Pemeriksaan: struktur harus sama persis dengan cadangan
do $$
declare beda text;
begin
  select string_agg(coalesce(a.sig, b.sig), ', ') into beda
  from cadangan_fase1.fungsi a
  full join (select p.oid::regprocedure::text sig, pg_get_functiondef(p.oid) def,
                    pg_get_userbyid(p.proowner) pemilik, p.proacl::text acl
             from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind in ('f', 'p')) b
    on a.sig = b.sig
  where (a.def, a.pemilik, a.acl) is distinct from (b.def, b.pemilik, b.acl);
  if beda is not null then raise exception 'GAGAL: fungsi berbeda dari cadangan: %', beda; end if;

  select string_agg(coalesce(a.nama, b.nama), ', ') into beda
  from cadangan_fase1.batasan a
  full join (select c.conrelid::regclass::text tabel, c.conname nama, pg_get_constraintdef(c.oid) def
             from pg_constraint c where c.connamespace = 'public'::regnamespace and c.conrelid <> 0) b
    on a.tabel = b.tabel and a.nama = b.nama
  where (a.def) is distinct from (b.def);
  if beda is not null then raise exception 'GAGAL: constraint berbeda dari cadangan: %', beda; end if;

  if exists (select 1 from pg_policies p where schemaname = 'public' and not exists
             (select 1 from cadangan_fase1.kebijakan k where k.tabel = p.tablename and k.nama = p.policyname))
     or exists (select 1 from information_schema.columns where table_schema = 'public' and column_name = 'tenant_id')
     or exists (select 1 from pg_roles where rolname = 'barbersync_app') then
    raise exception 'GAGAL: sisa Fase 1 masih ada';
  end if;

  if current_setting('fase1.mode') = 'latihan' then
    raise exception 'LATIHAN_MUNDUR_BERHASIL: struktur kembali sama dengan cadangan. Semua perubahan dibatalkan (mode latihan).';
  end if;
end $$;

select 'FASE1_DIMUNDURKAN' as hasil;
