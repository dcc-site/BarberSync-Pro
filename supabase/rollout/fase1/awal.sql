-- Fase 1 ke produksi: bagian AWAL naskah pasang (disusun oleh buat_naskah.py).
-- Seluruh naskah dikirim sebagai SATU kiriman SQL, sehingga berlaku semua atau tidak sama
-- sekali: bila satu pemeriksaan gagal, semua perubahan otomatis dibatalkan.
--
-- Bagian ini:
--  1. memeriksa produksi masih dalam keadaan sebelum Fase 1;
--  2. mengunci 23 tabel selama pemasangan (beberapa detik; permintaan aplikasi menunggu);
--  3. membuat cadangan di schema `cadangan_fase1` (salinan data + definisi fungsi,
--     constraint, RLS, policy) yang dipakai kembali.sql bila perlu mundur;
--  4. mencatat sidik data dan hasil fungsi aplikasi sebelum perubahan.

-- Daftar 22 tabel data toko yang diberi tenant_id (booking_rate_log tidak).
create function pg_temp.fase1_tabel_toko() returns text[] language sql immutable as $f$
  select array['activity_logs', 'appointments', 'barber_schedules', 'barber_shifts',
    'barber_slot_days', 'barber_time_off', 'barbers', 'branches', 'commission_payouts',
    'customers', 'employee_advances', 'expenses', 'payroll_protection', 'permissions',
    'products', 'profiles', 'services', 'shop_settings', 'stock_logs', 'transaction_items',
    'transactions', 'user_permissions']
$f$;

-- Bentuk baku JSON untuk membandingkan hasil sebelum/sesudah: kunci tenant_id dibuang di semua tingkat.
create function pg_temp.fase1_tanpa_tenant(j jsonb) returns jsonb language plpgsql immutable as $f$
begin
  return case jsonb_typeof(j)
    when 'object' then coalesce((select jsonb_object_agg(k, pg_temp.fase1_tanpa_tenant(v))
                                 from jsonb_each(j) e(k, v) where k <> 'tenant_id'), '{}'::jsonb)
    -- urutan elemen diabaikan: baris dengan kunci urut kembar (mis. created_at sama) boleh
    -- tampil dalam urutan berbeda bila rencana query berubah
    when 'array' then coalesce((select jsonb_agg(x order by x::text)
                                from (select pg_temp.fase1_tanpa_tenant(v) x from jsonb_array_elements(j) v) a), '[]'::jsonb)
    else j end;
end $f$;

-- Memanggil satu fungsi aplikasi sebagai akun `siapa` (uuid profil, atau 'anon' untuk booking
-- publik) seperti lewat PostgREST, lalu MEMBATALKAN semua efeknya. Mengembalikan md5 hasilnya.
create function pg_temp.fase1_panggil(f text, siapa text) returns text language plpgsql as $f$
declare v jsonb;
begin
  begin
    perform set_config('request.headers', '{}', true);
    if siapa = 'anon' then
      perform set_config('request.jwt.claim.sub', '', true);
      perform set_config('request.jwt.claims', '{"role":"anon"}', true);
      execute 'set local role anon';
    else
      perform set_config('request.jwt.claim.sub', siapa, true);
      perform set_config('request.jwt.claims', json_build_object('sub', siapa, 'role', 'authenticated')::text, true);
      execute 'set local role authenticated';
    end if;
    execute format('select to_jsonb(public.%I())', f) into v;
    execute 'reset role';
    if jsonb_typeof(v) = 'object' then v := v - 'serverDate'; end if;
    raise exception using errcode = 'P0B01',
      message = md5(coalesce(pg_temp.fase1_tanpa_tenant(v)::text, 'null'));
  exception
    when sqlstate 'P0B01' then return sqlerrm;
    when others then return 'GALAT: ' || sqlerrm;
  end;
end $f$;

set local lock_timeout = '10s';
set local statement_timeout = '120s';

-- 1. Pemeriksaan keadaan awal ------------------------------------------------------------
do $$
declare t text;
begin
  if current_setting('server_version_num')::int < 150000 then
    raise exception 'BATAL: butuh PostgreSQL 15+, server %', current_setting('server_version');
  end if;
  if to_regclass('public.tenants') is not null then
    raise exception 'BATAL: tabel tenants sudah ada (Fase 1 sudah terpasang?)';
  end if;
  if to_regnamespace('cadangan_fase1') is not null then
    raise exception 'BATAL: schema cadangan_fase1 sudah ada';
  end if;
  if exists (select 1 from pg_roles where rolname = 'barbersync_app') then
    raise exception 'BATAL: role barbersync_app sudah ada';
  end if;
  if not exists (select 1 from supabase_migrations.schema_migrations where version = '20261207090000') then
    raise exception 'BATAL: migrasi 20261207090000 (advance_branch_choice) belum tercatat';
  end if;
  if exists (select 1 from supabase_migrations.schema_migrations where version > '20261207090000') then
    raise exception 'BATAL: ada migrasi yang lebih baru dari 20261207090000: %',
      (select string_agg(version || ' ' || coalesce(name, ''), ', ')
         from supabase_migrations.schema_migrations where version > '20261207090000');
  end if;
  foreach t in array pg_temp.fase1_tabel_toko() loop
    if to_regclass('public.' || t) is null then
      raise exception 'BATAL: tabel % tidak ada', t;
    end if;
    if exists (select 1 from information_schema.columns
               where table_schema = 'public' and table_name = t and column_name = 'tenant_id') then
      raise exception 'BATAL: tabel % sudah punya kolom tenant_id', t;
    end if;
  end loop;
end $$;

-- 2. Kunci tabel (urutan tetap) -----------------------------------------------------------
lock table activity_logs, appointments, barber_schedules, barber_shifts, barber_slot_days,
  barber_time_off, barbers, branches, booking_rate_log, commission_payouts, customers,
  employee_advances, expenses, payroll_protection, permissions, products, profiles,
  services, shop_settings, stock_logs, transaction_items, transactions, user_permissions
  in access exclusive mode;

-- 3. Cadangan -----------------------------------------------------------------------------
create schema cadangan_fase1;
revoke all on schema cadangan_fase1 from public;
do $$
declare r record;
begin
  for r in select x from unnest(array['anon', 'authenticated', 'service_role']) x
           where exists (select 1 from pg_roles where rolname = x) loop
    execute format('revoke all on schema cadangan_fase1 from %I', r.x);
  end loop;
end $$;

create table cadangan_fase1.info as
  select now() as dibuat, current_setting('server_version') as versi_server;

do $$
declare t text;
begin
  foreach t in array pg_temp.fase1_tabel_toko() || array['booking_rate_log'] loop
    execute format('create table cadangan_fase1.%I as table public.%I', 'data_' || t, t);
  end loop;
end $$;

create table cadangan_fase1.fungsi as
  select p.oid::regprocedure::text as sig, pg_get_functiondef(p.oid) as def,
         pg_get_userbyid(p.proowner) as pemilik, p.proacl::text as acl
  from pg_proc p
  where p.pronamespace = 'public'::regnamespace and p.prokind in ('f', 'p');

create table cadangan_fase1.batasan as
  select c.conrelid::regclass::text as tabel, c.conname as nama, c.contype::text as jenis,
         pg_get_constraintdef(c.oid) as def
  from pg_constraint c
  where c.connamespace = 'public'::regnamespace and c.conrelid <> 0;

create table cadangan_fase1.rls as
  select relname as tabel, relrowsecurity as aktif, relforcerowsecurity as paksa
  from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r';

create table cadangan_fase1.kebijakan as
  select tablename as tabel, policyname as nama from pg_policies where schemaname = 'public';

-- 4. Sidik sebelum perubahan --------------------------------------------------------------
create temp table _fase1_sidik(tahap text, kunci text, nilai text) on commit drop;
