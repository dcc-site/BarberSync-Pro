-- Multi-tenant, langkah 5 bagian 1: isolasi data per tenant oleh database (Row Level Security).
-- Lihat docs/fase-1-persiapan.md.
--
-- Sebelumnya semua fungsi aplikasi dimiliki role "postgres", yang melewati RLS. Isolasi
-- per tenant harus ditulis manual di ~80 fungsi, dan satu filter yang terlewat membocorkan
-- data tanpa ketahuan. Sekarang:
-- * Role baru barbersync_app (nologin, tanpa BYPASSRLS) menjadi pemilik semua fungsi di
--   schema public, sehingga setiap query di dalam fungsi tersaring RLS.
-- * Tiap tabel data toko mendapat policy: hanya baris tenant_id = app_tenant_id().
-- * Tiga fungsi penentu tenant (current_tenant_id, default_tenant_id, app_tenant_id) tetap
--   milik postgres agar bisa membaca profiles/tenants tanpa terkena RLS dirinya sendiri.
-- * barbersync_app mewarisi role authenticated hanya agar bisa memanggil auth.uid()
--   (postgres tidak berwenang memberi akses schema auth). authenticated tidak punya hak tabel.
-- * app_assert menolak user dari tenant yang statusnya bukan 'active'.
-- * service_role (edge function) memiliki BYPASSRLS di Supabase, jadi tidak terpengaruh.
--
-- ATURAN BARU: setiap fungsi baru di schema public harus diberi
--   alter function ... owner to barbersync_app;
-- Tes supabase/tests/tenant_isolation_test.sql gagal bila ada fungsi yang lupa diubah.
-- JANGAN pernah memberi role barbersync_app ke authenticator / anon / authenticated.

do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'barbersync_app') then
    create role barbersync_app nologin noinherit;
  end if;
end $$;
grant barbersync_app to postgres;
grant authenticated to barbersync_app with inherit true;
grant usage, create on schema public to barbersync_app;

-- Tenant yang berlaku untuk query saat ini. Langkah 6 menambahkan tenant dari slug booking.
create or replace function app_tenant_id() returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(current_tenant_id(), default_tenant_id())
$$;
revoke all on function app_tenant_id() from public, anon, authenticated;
grant execute on function app_tenant_id() to barbersync_app, service_role;
grant execute on function current_tenant_id() to barbersync_app;
grant execute on function default_tenant_id() to barbersync_app;

-- Hak tabel + policy per tenant.
do $$
declare t text;
begin
  foreach t in array array[
    'activity_logs', 'appointments', 'barber_schedules', 'barber_shifts', 'barber_slot_days',
    'barber_time_off', 'barbers', 'branches', 'commission_payouts', 'customers',
    'employee_advances', 'expenses', 'payroll_protection', 'permissions', 'products',
    'profiles', 'services', 'shop_settings', 'stock_logs', 'transaction_items',
    'transactions', 'user_permissions'
  ] loop
    execute format('grant select, insert, update, delete on %I to barbersync_app', t);
    execute format('alter table %I enable row level security', t);
    execute format('drop policy if exists tenant_isolation on %I', t);
    execute format(
      'create policy tenant_isolation on %I to barbersync_app
         using (tenant_id = (select app_tenant_id()))
         with check (tenant_id = (select app_tenant_id()))', t);
  end loop;
end $$;

-- booking_rate_log: bukan data toko (catatan jumlah booking per IP).
grant select, insert, update, delete on booking_rate_log to barbersync_app;
grant usage, select, update on sequence booking_rate_log_id_seq to barbersync_app;
drop policy if exists app_all on booking_rate_log;
create policy app_all on booking_rate_log to barbersync_app using (true) with check (true);

-- tenants: fungsi aplikasi hanya boleh membaca (untuk cek status).
grant select on tenants to barbersync_app;
drop policy if exists app_read on tenants;
create policy app_read on tenants for select to barbersync_app using (true);

-- app_assert: tolak tenant nonaktif.
create or replace function app_assert(allowed text[]) returns text
language plpgsql security definer set search_path = public as $$
declare p profiles%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Sesi berakhir, silakan masuk lagi';
  end if;
  select * into p from profiles where id = auth.uid();
  if not found then
    raise exception 'Sesi tidak valid, silakan masuk lagi';
  end if;
  if lower(p.status) <> 'active' then
    raise exception 'Akun Anda sedang dinonaktifkan. Hubungi Admin.';
  end if;
  if not exists (select 1 from tenants where id = p.tenant_id and status = 'active') then
    raise exception 'Akses toko ini sedang dinonaktifkan. Hubungi pengelola BarberSync.';
  end if;
  if allowed is not null and not (p.role = any(allowed)) then
    raise exception 'Akses ditolak: Anda tidak memiliki izin untuk aksi ini.';
  end if;
  return p.role;
end $$;

-- Semua fungsi lain di schema public pindah ke barbersync_app.
do $$
declare f regprocedure;
begin
  for f in
    select p.oid::regprocedure from pg_proc p
     where p.pronamespace = 'public'::regnamespace
       and p.proname not in ('current_tenant_id', 'default_tenant_id', 'app_tenant_id')
       and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
  loop
    execute format('alter function %s owner to barbersync_app', f);
  end loop;
end $$;
