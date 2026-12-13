-- Tes status shift semua barber untuk Kasir ('openShifts' di get_all_app_data dan get_live_updates).
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_k uuid := gen_random_uuid(); u_a uuid := gen_random_uuid(); u_ob uuid := gen_random_uuid();
  r jsonb; l jsonb;
begin
  insert into auth.users(id, email) values (u_k, 'osk@t'), (u_a, 'osa@t'), (u_ob, 'osob@t');
  insert into profiles(id, name, email, role, status) values
    (u_k, 'Kasir', 'osk@t', 'admin', 'active'), (u_a, 'Adi', 'osa@t', 'barber', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id) values
    ('OS-K', u_k, 'Kasir', 'percent', 0, 'available', 'cashier', 'BRC-001'),
    ('OS-A', u_a, 'Adi', 'percent', 40, 'available', 'barber', 'BRC-001');

  -- Adi buka shift dari HP-nya sendiri, kasir juga buka shift
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  perform shift_open('{"opening_cash":0}');
  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true);
  perform shift_open('{"opening_cash":150000}');

  -- 1. kasir: shift lengkap Adi tetap tidak terlihat, tetapi status shift terbukanya terlihat
  r := get_all_app_data();
  if exists (select 1 from jsonb_array_elements(r->'barberShifts') x where x->>'barber_id' = 'OS-A') then
    raise exception 'TES GAGAL 1: kasir melihat data shift lengkap barber lain';
  end if;
  if not exists (select 1 from jsonb_array_elements(r->'openShifts') x where x->>'barber_id' = 'OS-A' and x->>'branch_id' = 'BRC-001') then
    raise exception 'TES GAGAL 1: shift Adi yang terbuka tidak terlihat di openShifts: %', r->'openShifts';
  end if;

  -- 2. tanpa data sensitif
  if exists (select 1 from jsonb_array_elements(r->'openShifts') x
             where x ?| array['opening_cash', 'open_lat', 'open_lng', 'open_note', 'id', 'tenant_id']) then
    raise exception 'TES GAGAL 2: openShifts berisi data sensitif: %', r->'openShifts';
  end if;

  -- 3. get_live_updates mengirim isi yang sama
  l := get_live_updates();
  if l->'openShifts' is distinct from r->'openShifts' then
    raise exception 'TES GAGAL 3: openShifts berbeda antara get_live_updates dan get_all_app_data';
  end if;

  -- 4. setelah Adi tutup shift, statusnya hilang
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  perform shift_close('{"closing_cash":0}');
  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true);
  if exists (select 1 from jsonb_array_elements(get_live_updates()->'openShifts') x where x->>'barber_id' = 'OS-A') then
    raise exception 'TES GAGAL 4: shift yang sudah ditutup masih tampil terbuka';
  end if;

  -- 5. toko lain tidak melihat shift toko ini
  insert into tenants(id, slug, name) values ('TNT-OS', 'uji-status-shift', 'Uji Status Shift');
  insert into profiles(id, name, email, role, status, tenant_id) values (u_ob, 'Owner Lain', 'osob@t', 'owner', 'active', 'TNT-OS');
  perform set_config('request.jwt.claims', json_build_object('sub', u_ob)::text, true);
  if exists (select 1 from jsonb_array_elements(get_all_app_data()->'openShifts') x where x->>'barber_id' like 'OS-%') then
    raise exception 'TES GAGAL 5: shift toko lain bocor';
  end if;
  raise notice 'Tes status shift di Kasir: SEMUA LULUS';
end $test$;
