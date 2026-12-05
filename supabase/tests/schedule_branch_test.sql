-- Tes penempatan cabang per hari pada jadwal kerja barber.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_a uuid := gen_random_uuid(); u_m uuid := gen_random_uuid();
  v_tmr date := today_wib()::date + 1;
  v_today date := today_wib()::date;
  v_wd int := extract(dow from today_wib()::date + 1)::int;
  v_wd0 int := extract(dow from today_wib()::date)::int;
  r jsonb; v text;
begin
  insert into branches(id, name, address, phone, is_active) values ('BRC-T2', 'Cabang Dua', 'Jl. Dua', '0', true);
  insert into auth.users(id, email) values (u_o, 'so@t'), (u_a, 'sa@t'), (u_m, 'sm@t');
  insert into profiles(id, name, email, role, status) values
    (u_o, 'Owner', 'so@t', 'owner', 'active'), (u_a, 'Andi', 'sa@t', 'barber', 'active'), (u_m, 'Mira', 'sm@t', 'manager', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id) values
    ('SB-A', u_a, 'Andi', 'percent', 40, 'available', 'barber', 'BRC-001'),
    ('SB-B', null, 'Bima', 'percent', 40, 'available', 'barber', 'BRC-001'),
    ('SB-M', u_m, 'Mira', 'percent', 0, 'available', 'barber', 'BRC-T2');

  -- 1. barber & manajer tidak boleh mengubah jadwal kerja (hanya Owner)
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  begin
    perform save_barber_schedule(jsonb_build_object('days', jsonb_build_array(
      jsonb_build_object('weekday', v_wd, 'is_working', true, 'start_time', '10:00', 'end_time', '18:00', 'branch_id', 'BRC-T2'))));
    raise exception 'TES GAGAL 1: barber bisa menyimpan jadwal';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
    if sqlerrm not like 'Hanya Owner%' then raise exception 'TES GAGAL 1: pesan tak terduga: %', sqlerrm; end if;
  end;
  begin
    perform save_barber_time_off(jsonb_build_object('off_date', v_tmr));
    raise exception 'TES GAGAL 1: barber bisa menambah libur';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  begin
    perform save_barber_slot_day(jsonb_build_object('barber_id', 'SB-B', 'slot_date', v_tmr, 'start_time', '10:00', 'end_time', '12:00'));
    raise exception 'TES GAGAL 1: barber bisa membuka slot barber lain';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  begin
    perform save_barber_schedule(jsonb_build_object('barber_id', 'SB-M', 'days', '[]'::jsonb));
    raise exception 'TES GAGAL 1: manajer bisa menyimpan jadwal';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  if barber_branch_on('SB-A', v_tmr) is distinct from 'BRC-001' then raise exception 'TES GAGAL 1: cabang default seharusnya cabang penempatan'; end if;

  -- 2. owner menempatkan Andi di Cabang Dua untuk besok & hari ini
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  begin
    perform save_barber_schedule(jsonb_build_object('barber_id', 'SB-A', 'days', jsonb_build_array(
      jsonb_build_object('weekday', v_wd, 'is_working', true, 'start_time', '10:00', 'end_time', '18:00', 'branch_id', 'TIDAK-ADA'))));
    raise exception 'TES GAGAL 2: cabang tidak dikenal seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform save_barber_schedule(jsonb_build_object('barber_id', 'SB-A', 'days', jsonb_build_array(
    jsonb_build_object('weekday', v_wd, 'is_working', true, 'start_time', '10:00', 'end_time', '18:00', 'branch_id', 'BRC-T2'),
    jsonb_build_object('weekday', v_wd0, 'is_working', true, 'start_time', '00:00', 'end_time', '23:59', 'branch_id', 'BRC-T2'))));
  if barber_branch_on('SB-A', v_tmr) is distinct from 'BRC-T2' then raise exception 'TES GAGAL 2: cabang per hari tidak tersimpan'; end if;
  -- owner menyimpan tanpa field cabang: cabang tetap
  perform save_barber_schedule(jsonb_build_object('barber_id', 'SB-A', 'days', jsonb_build_array(
    jsonb_build_object('weekday', v_wd, 'is_working', true, 'start_time', '10:00', 'end_time', '19:00'))));
  if barber_branch_on('SB-A', v_tmr) is distinct from 'BRC-T2' then raise exception 'TES GAGAL 2: cabang hilang saat jadwal disimpan tanpa cabang'; end if;

  -- 3. daftar barber booking online per cabang & tanggal
  -- (booking online hanya untuk tanggal yang dibuka di Slot Booking)
  perform save_barber_slot_day(jsonb_build_object('barber_id', 'SB-A', 'slot_date', v_tmr, 'start_time', '10:00', 'end_time', '19:00'));
  perform save_barber_slot_day(jsonb_build_object('barber_id', 'SB-B', 'slot_date', v_tmr, 'start_time', '09:00', 'end_time', '21:00'));
  perform set_config('request.jwt.claims', '', true);
  r := public_day_barbers(v_tmr, 'BRC-T2');
  if not exists (select 1 from jsonb_array_elements(r) x where x->>'id' = 'SB-A') then raise exception 'TES GAGAL 3: Andi seharusnya ada di Cabang Dua'; end if;
  if exists (select 1 from jsonb_array_elements(r) x where x->>'id' = 'SB-B') then raise exception 'TES GAGAL 3: Bima bukan di Cabang Dua'; end if;
  r := public_day_barbers(v_tmr, 'BRC-001');
  if exists (select 1 from jsonb_array_elements(r) x where x->>'id' = 'SB-A') then raise exception 'TES GAGAL 3: Andi besok tidak di Cabang Pusat'; end if;
  if not exists (select 1 from jsonb_array_elements(r) x where x->>'id' = 'SB-B') then raise exception 'TES GAGAL 3: Bima seharusnya di Cabang Pusat'; end if;
  if not exists (select 1 from jsonb_array_elements(public_booking_options()->'branches') x where x->>'id' = 'BRC-T2') then
    raise exception 'TES GAGAL 3: daftar cabang tidak ada di opsi booking';
  end if;
  -- libur seharian -> tidak tampil
  insert into barber_time_off(id, barber_id, off_date, start_time, end_time) values ('SB-OFF', 'SB-B', v_tmr, '', '');
  if not exists (select 1 from jsonb_array_elements(public_day_barbers(v_tmr, 'BRC-001')) x where x->>'id' = 'SB-B' and x->>'status' = 'off') then
    raise exception 'TES GAGAL 3: barber libur seharusnya berstatus off';
  end if;

  -- 4. booking online: cabang salah ditolak, cabang benar tersimpan
  begin
    perform public_create_booking(jsonb_build_object('name', 'Tamu', 'phone', '081234567801', 'service_id', 'SRV-001',
      'barber_id', 'SB-A', 'date', v_tmr, 'time', '10:00', 'branch_id', 'BRC-001'));
    raise exception 'TES GAGAL 4: booking di cabang yang salah seharusnya ditolak';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
    if sqlerrm not like 'Barber tidak bertugas di cabang ini%' then raise exception 'TES GAGAL 4: pesan tak terduga: %', sqlerrm; end if;
  end;
  perform public_create_booking(jsonb_build_object('name', 'Tamu', 'phone', '081234567801', 'service_id', 'SRV-001',
    'barber_id', 'SB-A', 'date', v_tmr, 'time', '10:00', 'branch_id', 'BRC-T2'));
  if (select branch_id from appointments where barber_id = 'SB-A' and appointment_date = v_tmr) is distinct from 'BRC-T2' then
    raise exception 'TES GAGAL 4: cabang booking tidak tersimpan';
  end if;
  -- pindah barber -> cabang ikut barber baru
  update appointments set barber_id = 'SB-B' where barber_id = 'SB-A' and appointment_date = v_tmr;
  if (select branch_id from appointments where barber_id = 'SB-B' and appointment_date = v_tmr) is distinct from 'BRC-001' then
    raise exception 'TES GAGAL 4: cabang tidak mengikuti barber baru';
  end if;

  -- 5. buka shift & transaksi tercatat di cabang hari ini (bukan cabang penempatan)
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  perform shift_open('{"opening_cash":0}');
  if (select branch_id from barber_shifts where barber_id = 'SB-A' and closed_at is null) is distinct from 'BRC-T2' then
    raise exception 'TES GAGAL 5: shift seharusnya di Cabang Dua';
  end if;
  r := create_transaction('{"payment_method":"Tunai","cash_received":100000,"items":[{"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"SB-A","qty":1,"unit_price":65000}]}');
  if r->'transaction'->>'branch_id' is distinct from 'BRC-T2' then raise exception 'TES GAGAL 5: transaksi seharusnya di Cabang Dua, dapat %', r->'transaction'->>'branch_id'; end if;

  -- 6. manajer Cabang Dua boleh menutup shift Andi yang bertugas di cabangnya hari ini
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  v := shift_target('SB-A');
  if v is distinct from 'SB-A' then raise exception 'TES GAGAL 6: manajer cabang tidak bisa mengatur shift'; end if;
  begin
    perform shift_target('SB-B');
    raise exception 'TES GAGAL 6: manajer seharusnya tidak bisa mengatur barber cabang lain';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  raise notice 'Tes cabang per hari: SEMUA LULUS';
end $test$;
