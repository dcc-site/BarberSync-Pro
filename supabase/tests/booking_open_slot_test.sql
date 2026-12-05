-- Tes: booking online hanya tersedia pada tanggal yang dibuka di Slot Booking.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid();
  v_tmr date := today_wib()::date + 1;
  v_lusa date := today_wib()::date + 2;
  r jsonb;
begin
  insert into auth.users(id, email) values (u_o, 'oo@t');
  insert into profiles(id, name, email, role, status) values (u_o, 'Owner', 'oo@t', 'owner', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role)
    values ('OB-A', null, 'Ari', 'percent', 40, 'available', 'barber');
  -- jadwal mingguan: masuk setiap hari
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time)
    select 'OB-A', g, true, '09:00', '21:00' from generate_series(0, 6) g;

  -- 1. belum membuka slot booking: tidak tampil, tidak ada jam, booking ditolak
  perform set_config('request.jwt.claims', '', true);
  if exists (select 1 from jsonb_array_elements(public_day_barbers(v_tmr, null)) x where x->>'id' = 'OB-A') then
    raise exception 'TES GAGAL 1: barber tanpa slot booking tampil di website';
  end if;
  if jsonb_array_length(public_barber_slots('OB-A', v_tmr::text, 'SRV-001')) <> 0 then
    raise exception 'TES GAGAL 1: barber tanpa slot booking punya jam tersedia';
  end if;
  begin
    perform public_create_booking(jsonb_build_object('name', 'Tamu', 'phone', '081234567890', 'service_id', 'SRV-001',
      'barber_id', 'OB-A', 'date', v_tmr, 'time', '10:00'));
    raise exception 'TES GAGAL 1: booking tanpa slot booking diterima';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
    if sqlerrm not like 'Barber belum membuka jadwal booking%' then raise exception 'TES GAGAL 1: pesan tak terduga: %', sqlerrm; end if;
  end;

  -- 2. owner membuka slot booking besok 13:00-15:00
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform save_barber_slot_day(jsonb_build_object('barber_id', 'OB-A', 'slot_date', v_tmr, 'start_time', '13:00', 'end_time', '15:00', 'max_bookings', 2));
  perform set_config('request.jwt.claims', '', true);
  if not exists (select 1 from jsonb_array_elements(public_day_barbers(v_tmr, null)) x where x->>'id' = 'OB-A') then
    raise exception 'TES GAGAL 2: barber dengan slot booking tidak tampil';
  end if;
  r := public_barber_slots('OB-A', v_tmr::text, 'SRV-001');
  if (select min(x->>'t') from jsonb_array_elements(r) x) <> '13:00' then
    raise exception 'TES GAGAL 2: jam seharusnya mulai 13:00, dapat %', r;
  end if;
  perform public_create_booking(jsonb_build_object('name', 'Tamu', 'phone', '081234567890', 'service_id', 'SRV-001',
    'barber_id', 'OB-A', 'date', v_tmr, 'time', '13:00'));

  -- 3. lusa (tidak dibuka) tetap tertutup
  if exists (select 1 from jsonb_array_elements(public_day_barbers(v_lusa, null)) x where x->>'id' = 'OB-A') then
    raise exception 'TES GAGAL 3: tanggal yang tidak dibuka ikut tampil';
  end if;
  -- 4. form booking staf tetap mengikuti jadwal kerja mingguan
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  if jsonb_array_length(staff_barber_slots('OB-A', v_lusa::text, 'SRV-001')) = 0 then
    raise exception 'TES GAGAL 4: form staf seharusnya tetap punya jam pada hari kerja';
  end if;
  perform set_config('request.jwt.claims', '', true);
  begin
    perform staff_barber_slots('OB-A', v_lusa::text, 'SRV-001');
    raise exception 'TES GAGAL 4: pengunjung anonim bisa memanggil staff_barber_slots';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  raise notice 'Tes booking wajib slot: SEMUA LULUS';
end $test$;
