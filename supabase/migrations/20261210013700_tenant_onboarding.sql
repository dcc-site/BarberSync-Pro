-- Multi-tenant: mendaftarkan toko (tenant) baru. Lihat docs/fase-1-produksi.md ("Setelah terpasang").
-- * platform_admins: akun pengelola platform BarberSync yang boleh membuat/menonaktifkan toko.
--   Diisi manual (SQL Editor). Tidak terlihat oleh aplikasi biasa.
-- * Fungsi platform_* dipanggil HANYA oleh edge function platform-tenants (service_role):
--   - platform_create_tenant: membuat tenant + isi awal (pengaturan toko, hak akses peran,
--     cabang utama, profil Owner) dalam satu transaksi. Akun login Owner dibuat lebih dulu
--     oleh edge function lewat Auth Admin API.
--   - platform_set_tenant_status: aktif / nonaktif. Toko utama (default) tidak bisa dinonaktifkan.
--   - platform_list_tenants: daftar toko dengan ringkasan jumlah data.
-- * Fungsi platform_* dimiliki postgres (melewati RLS, karena menulis ke tenant lain) dan
--   EXECUTE-nya dicabut dari public/anon/authenticated. tests/tenant_isolation_test.sql
--   memastikan tidak ada fungsi lain milik postgres dan fungsi platform_* tidak bisa dipanggil
--   oleh pengguna aplikasi.

create table if not exists platform_admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  note text not null default '',
  created_at text not null default now_wib()
);
alter table platform_admins enable row level security;
revoke all on platform_admins from anon, authenticated;
grant all on platform_admins to service_role;

create or replace function platform_create_tenant(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_slug text := lower(btrim(coalesce(payload->>'slug', '')));
  v_name text := btrim(coalesce(payload->>'name', ''));
  v_owner uuid := nullif(payload->>'owner_id', '')::uuid;
  v_owner_name text := btrim(coalesce(payload->>'owner_name', ''));
  v_owner_email text := lower(btrim(coalesce(payload->>'owner_email', '')));
  v_phone text := btrim(coalesce(payload->>'phone', ''));
  v_address text := btrim(coalesce(payload->>'address', ''));
  v_branch_name text := coalesce(nullif(btrim(coalesce(payload->>'branch_name', '')), ''), 'Cabang Utama');
  v_tenant text := gen_id('TNT');
  v_branch text := gen_id('BRC');
begin
  if v_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' or length(v_slug) not between 3 and 40 then
    raise exception 'Alamat toko hanya boleh huruf kecil, angka, dan tanda minus (3-40 karakter).';
  end if;
  if v_slug in ('admin', 'api', 'app', 'booking', 'login', 'platform', 'staging', 'www', 'barbersync', 'demo', 'test') then
    raise exception 'Alamat toko "%" tidak boleh dipakai.', v_slug;
  end if;
  if exists (select 1 from tenants where slug = v_slug) then
    raise exception 'Alamat toko "%" sudah dipakai toko lain.', v_slug;
  end if;
  if v_name = '' then raise exception 'Nama toko wajib diisi.'; end if;
  if v_owner is null or v_owner_name = '' or v_owner_email = '' then
    raise exception 'Data Owner (akun, nama, email) wajib diisi.';
  end if;
  if not exists (select 1 from auth.users where id = v_owner) then
    raise exception 'Akun login Owner tidak ditemukan.';
  end if;
  if exists (select 1 from profiles where id = v_owner) then
    raise exception 'Akun Owner sudah terdaftar di toko lain.';
  end if;

  insert into tenants(id, slug, name) values (v_tenant, v_slug, v_name);

  insert into shop_settings(tenant_id, key, value) values
    (v_tenant, 'shop_name', v_name),
    (v_tenant, 'shop_address', v_address),
    (v_tenant, 'shop_phone', v_phone),
    (v_tenant, 'logo_url', ''),
    (v_tenant, 'receipt_footer', 'Terima kasih telah berkunjung! Simpan struk ini sebagai bukti transaksi sah.'),
    (v_tenant, 'bonus_policy', 'Bonus diberikan otomatis apabila total omzet layanan barber mencapai target bulanan.'),
    (v_tenant, 'loyalty_points_per_amount', '10000'),
    (v_tenant, 'loyalty_points_earned', '10'),
    (v_tenant, 'loyalty_redemption_rate', '1000'),
    (v_tenant, 'commission_min_per_service', '10000'),
    (v_tenant, 'shift_required', 'true');

  insert into permissions(tenant_id, role, allowed_modules) values
    (v_tenant, 'owner',   'all'),
    (v_tenant, 'manager', 'dashboard,pos,booking,queue,customers,commissions,reports,permissions'),
    (v_tenant, 'admin',   'dashboard,pos,booking,queue'),
    (v_tenant, 'barber',  'dashboard,pos,booking,queue,commissions');

  insert into branches(tenant_id, id, name, address, phone, is_active)
  values (v_tenant, v_branch, v_branch_name, v_address, v_phone, true);

  insert into profiles(tenant_id, id, name, email, role, status)
  values (v_tenant, v_owner, v_owner_name, v_owner_email, 'owner', 'active');

  insert into activity_logs(tenant_id, id, user_id, action, details)
  values (v_tenant, gen_id('ACT'), 'SYSTEM', 'CREATE_TENANT', 'Toko didaftarkan oleh pengelola platform');

  return jsonb_build_object('success', true, 'tenant_id', v_tenant, 'slug', v_slug,
                            'branch_id', v_branch, 'message', 'Toko baru berhasil didaftarkan.');
end $$;

create or replace function platform_set_tenant_status(p_tenant_id text, p_status text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if p_status not in ('active', 'suspended') then raise exception 'Status tidak dikenal.'; end if;
  if not exists (select 1 from tenants where id = p_tenant_id) then raise exception 'Toko tidak ditemukan.'; end if;
  if p_status = 'suspended' and exists (select 1 from tenants where id = p_tenant_id and is_default) then
    raise exception 'Toko utama tidak dapat dinonaktifkan.';
  end if;
  update tenants set status = p_status where id = p_tenant_id;
  return jsonb_build_object('success', true, 'message',
    case when p_status = 'active' then 'Toko diaktifkan.' else 'Toko dinonaktifkan.' end);
end $$;

create or replace function platform_list_tenants() returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', t.id, 'slug', t.slug, 'name', t.name, 'status', t.status,
      'is_default', t.is_default, 'created_at', t.created_at,
      'branches', (select count(*) from branches b where b.tenant_id = t.id),
      'staff', (select count(*) from profiles p where p.tenant_id = t.id and p.status = 'active'),
      'owners', (select coalesce(jsonb_agg(jsonb_build_object('name', p.name, 'email', p.email) order by p.name), '[]'::jsonb)
                   from profiles p where p.tenant_id = t.id and p.role = 'owner'),
      'transactions_30d', (select count(*) from transactions x where x.tenant_id = t.id
                             and x.created_at >= to_char(now() at time zone 'Asia/Jakarta' - interval '30 days', 'YYYY-MM-DD'))
    ) order by t.is_default desc, t.created_at), '[]'::jsonb)
  from tenants t
$$;

revoke all on function platform_create_tenant(jsonb) from public, anon, authenticated;
revoke all on function platform_set_tenant_status(text, text) from public, anon, authenticated;
revoke all on function platform_list_tenants() from public, anon, authenticated;
grant execute on function platform_create_tenant(jsonb) to service_role;
grant execute on function platform_set_tenant_status(text, text) to service_role;
grant execute on function platform_list_tenants() to service_role;
