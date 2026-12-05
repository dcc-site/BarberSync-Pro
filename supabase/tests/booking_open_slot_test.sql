-- Tes: booking online hanya pada tanggal yang dibuka di Slot Booking; barber membuka slot sendiri.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_a uuid := gen_random_uuid(); u_c uuid := gen_random_uuid();
  v_tmr date := today_wib()::date + 1;
  v_lusa date := today_wib()::date + 2;
  r jsonb;
begin
  insert into auth.users(id, email) values (u_o, 'oo@t'), (u_a, 'oa@t'), (u_c, 'oc@t');
  insert into profiles(id, name, email, role, status) values
    (u_o, 'Owner', 'oo@t', 'owner', 'active'), (u_a, 'Ari', 'oa@t', 'barber', 'active'), (u_c, 'Cici', 'oc@t', 'admin', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role) values
    ('OB-A', u_a, 'Ari', 'percent', 40, 'available', 'barber'),
    ('OB-B', null, 'Beni', 'percent', 40, 'available', 'barber');
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time)
    select 'OB-A', g, true, '09:00', '21:00' from generate_series(0, 6) g;

  -- 1. belum membuka slot: tetap tampil (open=false), tanpa jam, booking ditolak
  perform set_config('request.jwt.claims', '', true);
  if not exists (select 1 from jsonb_array_elements(public_day_barbers(v_tmr, null)) x
                  where x->>'id' = 'OB-A' and x->>'status' = 'not_open' and (x->>'open')::boolean = false) then
    raise exception 'TES GAGAL 1: barber tanpa slot seharusnya tampil dengan status not_open';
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

  -- 2. barber membuka slot booking miliknya sendiri; tidak boleh untuk barber lain
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  perform save_barber_slot_day(jsonb_build_object('slot_date', v_tmr, 'start_time', '13:00', 'end_time', '15:00', 'max_bookings', 2));
  begin
    perform save_barber_slot_day(jsonb_build_object('barber_id', 'OB-B', 'slot_date', v_tmr, 'start_time', '13:00', 'end_time', '15:00'));
    raise exception 'TES GAGAL 2: barber bisa membuka slot barber lain';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
    if sqlerrm not like 'Anda hanya dapat mengatur slot booking Anda sendiri%' then raise exception 'TES GAGAL 2: pesan tak terduga: %', sqlerrm; end if;
  end;
  begin
    perform save_barber_schedule(jsonb_build_object('days', '[]'::jsonb));
    raise exception 'TES GAGAL 2: barber bisa mengubah jadwal kerja mingguan';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  -- kasir tidak boleh
  perform set_config('request.jwt.claims', json_build_object('sub', u_c)::text, true);
  begin
    perform save_barber_slot_day(jsonb_build_object('barber_id', 'OB-B', 'slot_date', v_tmr));
    raise exception 'TES GAGAL 2: kasir bisa membuka slot';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 3. setelah dibuka: status open, jam sesuai slot, booking diterima
  perform set_config('request.jwt.claims', '', true);
  if not exists (select 1 from jsonb_array_elements(public_day_barbers(v_tmr, null)) x
                  where x->>'id' = 'OB-A' and x->>'status' = 'open') then
    raise exception 'TES GAGAL 3: barber dengan slot booking seharusnya open';
  end if;
  r := public_barber_slots('OB-A', v_tmr::text, 'SRV-001');
  if (select min(x->>'t') from jsonb_array_elements(r) x) <> '13:00' then
    raise exception 'TES GAGAL 3: jam seharusnya mulai 13:00, dapat %', r;
  end if;
  perform public_create_booking(jsonb_build_object('name', 'Tamu', 'phone', '081234567890', 'service_id', 'SRV-001',
    'barber_id', 'OB-A', 'date', v_tmr, 'time', '13:00'));
  -- lusa tidak dibuka
  if not exists (select 1 from jsonb_array_elements(public_day_barbers(v_lusa, null)) x
                  where x->>'id' = 'OB-A' and x->>'status' = 'not_open') then
    raise exception 'TES GAGAL 3: tanggal yang tidak dibuka seharusnya not_open';
  end if;

  -- 4. barber menghapus slot miliknya sendiri
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  perform save_barber_slot_day(jsonb_build_object('slot_date', v_lusa, 'start_time', '10:00', 'end_time', '12:00'));
  perform delete_barber_slot_day('OB-A', v_lusa::text);
  if barber_booking_open('OB-A', v_lusa) then raise exception 'TES GAGAL 4: slot tidak terhapus'; end if;

  -- 5. form booking staf tetap mengikuti jadwal kerja mingguan
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  if jsonb_array_length(staff_barber_slots('OB-A', v_lusa::text, 'SRV-001')) = 0 then
    raise exception 'TES GAGAL 5: form staf seharusnya tetap punya jam pada hari kerja';
  end if;
  perform set_config('request.jwt.claims', '', true);
  begin
    perform staff_barber_slots('OB-A', v_lusa::text, 'SRV-001');
    raise exception 'TES GAGAL 5: pengunjung anonim bisa memanggil staff_barber_slots';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  raise notice 'Tes slot booking oleh barber: SEMUA LULUS';
end $test$;
