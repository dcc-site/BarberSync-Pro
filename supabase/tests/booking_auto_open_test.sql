-- Tes slot booking otomatis dari jadwal kerja mingguan (pengaturan toko booking_auto_open).
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_a uuid := gen_random_uuid();
  d1 date := today_wib()::date + 1;   -- hari kerja, kuota 1
  d2 date := today_wib()::date + 2;   -- libur mingguan
  d3 date := today_wib()::date + 3;   -- hari kerja, izin libur seharian
  d4 date := today_wib()::date + 4;   -- hari kerja, slot tanggal khusus 13:00-15:00
  r jsonb;
  st text;
begin
  insert into auth.users(id, email) values (u_o, 'ao@t'), (u_a, 'aa@t');
  insert into profiles(id, name, email, role, status) values
    (u_o, 'Owner', 'ao@t', 'owner', 'active'), (u_a, 'Ari', 'aa@t', 'barber', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role) values
    ('AO-A', u_a, 'Ari', 'percent', 40, 'available', 'barber');
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, max_bookings)
    select 'AO-A', g, g <> extract(dow from d2)::int, '10:00', '18:00',
           case when g = extract(dow from d1)::int then 1 end
      from generate_series(0, 6) g;
  insert into barber_time_off(id, barber_id, off_date, start_time, end_time, reason)
    values ('AO-OFF', 'AO-A', d3, '', '', 'izin');
  insert into barber_slot_days(barber_id, slot_date, start_time, end_time, max_bookings)
    values ('AO-A', d4, '13:00', '15:00', 2);

  -- toko lain dengan barber berjadwal, pengaturannya tidak ikut menyala
  insert into tenants(id, slug, name, plan) values ('TNT-AX', 'toko-ax', 'Toko AX', 'pro');
  insert into barbers(id, name, commission_type, commission_value, status, staff_role, tenant_id)
    values ('AX-B', 'Bima', 'percent', 40, 'available', 'barber', 'TNT-AX');
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, tenant_id)
    select 'AX-B', g, true, '10:00', '18:00', 'TNT-AX' from generate_series(0, 6) g;

  -- 1. pengaturan mati (bawaan): hari kerja tetap belum dibuka
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.headers', '{}', true);
  if barber_booking_open('AO-A', d1) then raise exception 'TES GAGAL 1: terbuka tanpa pengaturan'; end if;

  -- 2. barber tidak boleh menyalakan pengaturan toko
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  begin
    perform save_shop_settings('{"booking_auto_open":"true"}');
    raise exception 'TES GAGAL 2: barber bisa mengubah pengaturan toko';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 3. Owner menyalakan: hari kerja terbuka dengan jam dari jadwal mingguan
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform save_shop_settings('{"booking_auto_open":"true"}');
  perform set_config('request.jwt.claims', '', true);
  select x->>'status' into st from jsonb_array_elements(public_day_barbers(d1, null)) x where x->>'id' = 'AO-A';
  if st is distinct from 'open' then raise exception 'TES GAGAL 3: status hari kerja %', st; end if;
  r := public_barber_slots('AO-A', d1::text, 'SRV-001');
  if (select min(x->>'t') from jsonb_array_elements(r) x) <> '10:00'
     or (select max(x->>'t') from jsonb_array_elements(r) x) >= '18:00' then
    raise exception 'TES GAGAL 3: jam seharusnya 10:00-18:00, dapat %', r;
  end if;
  perform public_create_booking(jsonb_build_object('name', 'Tamu Satu', 'phone', '081234567801', 'service_id', 'SRV-001',
    'barber_id', 'AO-A', 'date', d1, 'time', '10:00'));

  -- 4. kuota/hari dari jadwal mingguan: booking kedua ditolak
  begin
    perform public_create_booking(jsonb_build_object('name', 'Tamu Dua', 'phone', '081234567802', 'service_id', 'SRV-001',
      'barber_id', 'AO-A', 'date', d1, 'time', '14:00'));
    raise exception 'TES GAGAL 4: kuota harian dari jadwal tidak berlaku';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
    if sqlerrm not like '%sudah penuh%' then raise exception 'TES GAGAL 4: pesan tak terduga: %', sqlerrm; end if;
  end;

  -- 5. libur mingguan dan izin libur seharian tetap tertutup
  select x->>'status' into st from jsonb_array_elements(public_day_barbers(d2, null)) x where x->>'id' = 'AO-A';
  if st is distinct from 'not_open' then raise exception 'TES GAGAL 5: libur mingguan berstatus %', st; end if;
  if jsonb_array_length(public_barber_slots('AO-A', d2::text, 'SRV-001')) <> 0 then
    raise exception 'TES GAGAL 5: libur mingguan punya jam';
  end if;
  select x->>'status' into st from jsonb_array_elements(public_day_barbers(d3, null)) x where x->>'id' = 'AO-A';
  if st is distinct from 'off' then raise exception 'TES GAGAL 5: izin libur berstatus %', st; end if;
  if exists (select 1 from jsonb_array_elements(public_barber_slots('AO-A', d3::text, 'SRV-001')) x where (x->>'ok')::boolean) then
    raise exception 'TES GAGAL 5: izin libur punya jam tersedia';
  end if;

  -- 6. slot tanggal khusus tetap mengalahkan jadwal mingguan
  r := public_barber_slots('AO-A', d4::text, 'SRV-001');
  if (select min(x->>'t') from jsonb_array_elements(r) x) <> '13:00'
     or (select max(x->>'t') from jsonb_array_elements(r) x) >= '15:00' then
    raise exception 'TES GAGAL 6: slot khusus seharusnya 13:00-15:00, dapat %', r;
  end if;

  -- 7. toko lain tidak ikut terbuka
  perform set_config('request.headers', '{"x-barbersync-toko": "toko-ax"}', true);
  if barber_booking_open('AX-B', d1) then raise exception 'TES GAGAL 7: pengaturan bocor ke toko lain'; end if;
  perform set_config('request.headers', '{}', true);

  -- 8. dimatikan lagi: kembali seperti semula
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform save_shop_settings('{"booking_auto_open":"false"}');
  perform set_config('request.jwt.claims', '', true);
  if barber_booking_open('AO-A', d1) or not barber_booking_open('AO-A', d4) then
    raise exception 'TES GAGAL 8: setelah dimatikan';
  end if;

  raise notice 'Tes slot booking otomatis: SEMUA LULUS';
end $test$;
