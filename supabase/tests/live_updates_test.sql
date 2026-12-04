-- Tes get_live_updates: hanya data terbaru, aturan akses sama seperti get_all_app_data.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_a uuid := gen_random_uuid(); u_b uuid := gen_random_uuid(); u_o uuid := gen_random_uuid();
  r jsonb; v_full jsonb;
begin
  insert into auth.users(id, email) values (u_a, 'la@t'), (u_b, 'lb@t'), (u_o, 'lo@t');
  insert into profiles(id, name, email, role, status) values
    (u_a, 'Andi', 'la@t', 'barber', 'active'), (u_b, 'Budi', 'lb@t', 'barber', 'active'), (u_o, 'Owner', 'lo@t', 'owner', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id) values
    ('LT-A', u_a, 'Andi', 'percent', 40, 'available', 'barber', 'BRC-001'),
    ('LT-B', u_b, 'Budi', 'percent', 40, 'available', 'barber', 'BRC-001');
  insert into customers(id, name, phone) values ('LT-C1', 'Pelanggan Baru', '0811'), ('LT-C2', 'Pelanggan Lama', '0812');
  insert into appointments(id, type, customer_id, barber_id, service_id, appointment_date, appointment_time, status, source)
  values ('LT-AP1', 'booking', 'LT-C1', 'LT-A', 'SRV-001', today_wib()::date + 1, '10:00', 'pending', 'website'),
         ('LT-AP2', 'booking', 'LT-C2', 'LT-A', 'SRV-001', today_wib()::date - 10, '10:00', 'done', 'website');

  -- 1. tanpa login ditolak
  perform set_config('request.jwt.claims', '', true);
  begin
    perform get_live_updates();
    raise exception 'TES GAGAL 1: tanpa login seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  perform shift_open('{"opening_cash":0}');
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  perform shift_open('{"opening_cash":0}');

  -- 2. owner: booking baru & pelanggannya ada, booking lama tidak; kedua shift terlihat lengkap
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  r := get_live_updates();
  if not exists (select 1 from jsonb_array_elements(r->'appointments') x where x->>'id' = 'LT-AP1') then raise exception 'TES GAGAL 2: booking baru tidak ada'; end if;
  if exists (select 1 from jsonb_array_elements(r->'appointments') x where x->>'id' = 'LT-AP2') then raise exception 'TES GAGAL 2: booking lama ikut terkirim'; end if;
  if not exists (select 1 from jsonb_array_elements(r->'customers') x where x->>'id' = 'LT-C1') then raise exception 'TES GAGAL 2: pelanggan booking baru tidak ada'; end if;
  if exists (select 1 from jsonb_array_elements(r->'customers') x where x->>'id' = 'LT-C2') then raise exception 'TES GAGAL 2: pelanggan lama ikut terkirim'; end if;
  if (select count(*) from jsonb_array_elements(r->'barberShifts') x where x->>'barber_id' in ('LT-A', 'LT-B')) <> 2 then raise exception 'TES GAGAL 2: owner seharusnya melihat 2 shift'; end if;
  if r->'serverDate' is distinct from to_jsonb(today_wib()) then raise exception 'TES GAGAL 2: serverDate salah'; end if;

  -- 3. data shift sama dengan get_all_app_data untuk baris yang sama
  v_full := get_all_app_data();
  if (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(r->'barberShifts') x where x->>'barber_id' like 'LT-%')
     is distinct from (select jsonb_agg(x order by x->>'id') from jsonb_array_elements(v_full->'barberShifts') x where x->>'barber_id' like 'LT-%')
  then raise exception 'TES GAGAL 3: isi shift berbeda dengan get_all_app_data'; end if;

  -- 4. barber hanya melihat shift miliknya, tanpa koordinat lokasi
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  r := get_live_updates();
  if exists (select 1 from jsonb_array_elements(r->'barberShifts') x where x->>'barber_id' = 'LT-B') then raise exception 'TES GAGAL 4: barber melihat shift orang lain'; end if;
  if not exists (select 1 from jsonb_array_elements(r->'barberShifts') x where x->>'barber_id' = 'LT-A') then raise exception 'TES GAGAL 4: shift sendiri tidak ada'; end if;
  if exists (select 1 from jsonb_array_elements(r->'barberShifts') x where x ? 'open_lat') then raise exception 'TES GAGAL 4: koordinat lokasi bocor ke barber'; end if;
  raise notice 'Tes pembaruan langsung: SEMUA LULUS';
end $test$;
