-- Tes jadwal booking mingguan terpisah dari jadwal kerja (barber_booking_schedules).
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_a uuid := gen_random_uuid(); u_b uuid := gen_random_uuid();
  d1 date := today_wib()::date + 1;   -- booking buka 19:00-21:00 (di luar jam kerja), kuota 1
  d2 date := today_wib()::date + 2;   -- hari kerja, booking tutup, ada slot tanggal khusus
  d3 date := today_wib()::date + 3;   -- hari kerja, booking tutup
  r jsonb; st text; days jsonb;
begin
  insert into auth.users(id, email) values (u_o, 'jbo@t'), (u_a, 'jba@t'), (u_b, 'jbb@t');
  insert into profiles(id, name, email, role, status) values
    (u_o, 'Owner', 'jbo@t', 'owner', 'active'), (u_a, 'Ari', 'jba@t', 'barber', 'active'),
    (u_b, 'Bima', 'jbb@t', 'barber', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role) values
    ('JB-A', u_a, 'Ari', 'percent', 40, 'available', 'barber'),
    ('JB-B', u_b, 'Bima', 'percent', 40, 'available', 'barber');
  -- jadwal kerja: setiap hari 10:00-18:00
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time)
    select b, g, true, '10:00', '18:00' from generate_series(0, 6) g, unnest(array['JB-A','JB-B']) b;
  insert into barber_slot_days(barber_id, slot_date, start_time, end_time, max_bookings)
    values ('JB-A', d2, '13:00', '15:00', 2);
  perform set_config('request.headers', '{}', true);

  -- 1. tanpa jadwal booking dan tanpa booking otomatis: hari kerja belum dibuka (perilaku lama)
  perform set_config('request.jwt.claims', '', true);
  if barber_booking_open('JB-A', d1) then raise exception 'TES GAGAL 1: terbuka tanpa jadwal booking'; end if;

  -- 2. barber tidak boleh mengatur jadwal booking barber lain
  days := (select jsonb_agg(jsonb_build_object('weekday', g,
            'is_open', g = extract(dow from d1)::int, 'start_time', '19:00', 'end_time', '21:00',
            'max_bookings', case when g = extract(dow from d1)::int then 1 end)) from generate_series(0, 6) g);
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  begin
    perform save_barber_booking_schedule(jsonb_build_object('barber_id', 'JB-A', 'days', days));
    raise exception 'TES GAGAL 2: barber bisa mengatur jadwal booking barber lain';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 3. barber mengatur jadwal booking sendiri: hanya hari d1, jam 19:00-21:00 (di luar jam kerja)
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  perform save_barber_booking_schedule(jsonb_build_object('barber_id', 'JB-A', 'days', days));
  if (select count(*) from barber_booking_schedules where barber_id = 'JB-A') <> 7 then
    raise exception 'TES GAGAL 3: jadwal booking tidak tersimpan 7 hari';
  end if;
  perform set_config('request.jwt.claims', '', true);
  select x->>'status' into st from jsonb_array_elements(public_day_barbers(d1, null)) x where x->>'id' = 'JB-A';
  if st is distinct from 'open' then raise exception 'TES GAGAL 3: status d1 %', st; end if;
  r := public_barber_slots('JB-A', d1::text, 'SRV-001');
  if (select min(x->>'t') from jsonb_array_elements(r) x) <> '19:00'
     or (select max(x->>'t') from jsonb_array_elements(r) x) >= '21:00' then
    raise exception 'TES GAGAL 3: jam booking seharusnya 19:00-21:00, dapat %', r;
  end if;

  -- 4. hari kerja yang tidak dibuka di jadwal booking tetap tertutup
  select x->>'status' into st from jsonb_array_elements(public_day_barbers(d3, null)) x where x->>'id' = 'JB-A';
  if st is distinct from 'not_open' then raise exception 'TES GAGAL 4: status d3 %', st; end if;
  if jsonb_array_length(public_barber_slots('JB-A', d3::text, 'SRV-001')) <> 0 then
    raise exception 'TES GAGAL 4: hari tutup booking punya jam';
  end if;

  -- 5. booking di luar jam kerja berhasil; kuota/hari dari jadwal booking berlaku
  perform public_create_booking(jsonb_build_object('name', 'Tamu Satu', 'phone', '081234567811', 'service_id', 'SRV-001',
    'barber_id', 'JB-A', 'date', d1, 'time', '19:00'));
  begin
    perform public_create_booking(jsonb_build_object('name', 'Tamu Dua', 'phone', '081234567812', 'service_id', 'SRV-001',
      'barber_id', 'JB-A', 'date', d1, 'time', '20:00'));
    raise exception 'TES GAGAL 5: kuota jadwal booking tidak berlaku';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
    if sqlerrm not like '%sudah penuh%' then raise exception 'TES GAGAL 5: pesan tak terduga: %', sqlerrm; end if;
  end;

  -- 6. slot tanggal khusus tetap mengalahkan jadwal booking
  r := public_barber_slots('JB-A', d2::text, 'SRV-001');
  if (select min(x->>'t') from jsonb_array_elements(r) x) <> '13:00'
     or (select max(x->>'t') from jsonb_array_elements(r) x) >= '15:00' then
    raise exception 'TES GAGAL 6: slot khusus seharusnya 13:00-15:00, dapat %', r;
  end if;

  -- 7. booking otomatis toko menyala: barber dengan jadwal booking tetap ikut jadwal booking,
  --    barber tanpa jadwal booking ikut jadwal kerja
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform save_shop_settings('{"booking_auto_open":"true"}');
  perform set_config('request.jwt.claims', '', true);
  if barber_booking_open('JB-A', d3) then raise exception 'TES GAGAL 7: jadwal kerja mengalahkan jadwal booking'; end if;
  if not barber_booking_open('JB-B', d3) then raise exception 'TES GAGAL 7: barber tanpa jadwal booking tidak ikut jadwal kerja'; end if;

  -- 8. libur seharian tetap menutup hari buka booking
  insert into barber_time_off(id, barber_id, off_date, start_time, end_time, reason) values ('JB-OFF', 'JB-A', d1, '', '', 'izin');
  select x->>'status' into st from jsonb_array_elements(public_day_barbers(d1, null)) x where x->>'id' = 'JB-A';
  if st is distinct from 'off' then raise exception 'TES GAGAL 8: izin libur berstatus %', st; end if;
  delete from barber_time_off where id = 'JB-OFF';

  -- 9. data aplikasi memuat jadwal booking
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  if jsonb_array_length(get_all_app_data()->'barberBookingSchedules') <> 7 then
    raise exception 'TES GAGAL 9: barberBookingSchedules tidak lengkap';
  end if;

  -- 10. jam tidak valid ditolak
  begin
    perform save_barber_booking_schedule(jsonb_build_object('barber_id', 'JB-B',
      'days', jsonb_build_array(jsonb_build_object('weekday', 1, 'is_open', true, 'start_time', '20:00', 'end_time', '19:00'))));
    raise exception 'TES GAGAL 10: jam terbalik diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 11. hapus jadwal booking: kembali ke cara lama (otomatis dari jadwal kerja)
  perform save_barber_booking_schedule(jsonb_build_object('barber_id', 'JB-A', 'clear', true));
  perform set_config('request.jwt.claims', '', true);
  if exists (select 1 from barber_booking_schedules where barber_id = 'JB-A') then raise exception 'TES GAGAL 11: tidak terhapus'; end if;
  r := public_barber_slots('JB-A', d3::text, 'SRV-001');
  if not barber_booking_open('JB-A', d3) or (select min(x->>'t') from jsonb_array_elements(r) x) <> '10:00' then
    raise exception 'TES GAGAL 11: setelah dihapus tidak kembali ke jadwal kerja, dapat %', r;
  end if;

  raise notice 'Tes jadwal booking terpisah: SEMUA LULUS';
end $test$;
