-- Multi-tenant, langkah 6: booking publik per toko (lihat docs/fase-1-persiapan.md).
-- * Halaman booking mengirim slug toko lewat header HTTP "x-barbersync-toko"
--   (link: /booking?toko=<slug>). PostgREST menaruh header di setting request.headers.
-- * app_tenant_id() memakai header itu HANYA bila tidak ada user login. User yang login
--   selalu terkunci ke tenant profilnya; header diabaikan.
-- * Slug tidak dikenal atau tenant nonaktif -> null: tidak ada data yang terlihat dan
--   penyimpanan ditolak (tenant_id wajib). Tanpa header -> tenant default (link lama tetap jalan).
-- * Tanpa login, hanya 6 fungsi public_* (dan public_tenant_info) yang bisa dipanggil;
--   fungsi lain menolak lewat app_assert.
-- * Nilai bawaan tenant_id di 22 tabel kini app_tenant_id(), agar booking dengan slug
--   masuk ke toko yang dituju.

create or replace function app_tenant_id() returns text
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v_t text := current_tenant_id(); v_h text; v_slug text;
begin
  if v_t is not null then return v_t; end if;
  if auth.uid() is null then
    v_h := nullif(current_setting('request.headers', true), '');
    v_slug := lower(btrim(v_h::json->>'x-barbersync-toko'));
    if v_slug is not null and v_slug <> '' then
      return (select id from tenants where slug = v_slug and status = 'active');
    end if;
  end if;
  return default_tenant_id();
end $$;
-- hak akses fungsi tidak berubah oleh create or replace (barbersync_app & service_role)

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
    execute format('alter table %I alter column tenant_id set default app_tenant_id()', t);
  end loop;
end $$;

-- Info toko untuk halaman booking: apakah slug dikenal dan aktif.
create or replace function public_tenant_info() returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(
    (select jsonb_build_object('found', true, 'slug', t.slug, 'name', t.name)
       from tenants t where t.id = app_tenant_id() and t.status = 'active'),
    jsonb_build_object('found', false))
$$;
alter function public_tenant_info() owner to barbersync_app;
revoke all on function public_tenant_info() from public;
grant execute on function public_tenant_info() to anon, authenticated;
