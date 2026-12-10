-- Multi-tenant, langkah 3: data baru masuk tenant milik user yang login (lihat docs/fase-1-persiapan.md).
-- * current_tenant_id(): tenant dari profil user yang login; null bila tidak login atau
--   profil belum ada.
-- * default_tenant_id(): tenant default (toko utama).
-- * Nilai bawaan tenant_id di 22 tabel menjadi coalesce(current_tenant_id(), default_tenant_id()).
--   Tanpa login (booking publik, edge function admin-users) data tetap masuk tenant default,
--   sama seperti sekarang. Langkah 6-7 akan menentukan tenant secara eksplisit di jalur itu.
-- * Baris lama tidak diubah (mengganti nilai bawaan tidak menulis ulang tabel).
-- * PERINGATAN: fungsi aplikasi belum memfilter tenant (langkah 5). Jangan membuat tenant
--   kedua di produksi sebelum langkah 5-7 selesai.

create or replace function current_tenant_id() returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select tenant_id from profiles where id = auth.uid()
$$;

create or replace function default_tenant_id() returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select id from tenants where is_default
$$;

revoke all on function current_tenant_id() from public, anon, authenticated;
revoke all on function default_tenant_id() from public, anon, authenticated;
grant execute on function current_tenant_id() to service_role;
grant execute on function default_tenant_id() to service_role;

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
    execute format(
      'alter table %I alter column tenant_id set default coalesce(current_tenant_id(), default_tenant_id())', t);
  end loop;
end $$;
