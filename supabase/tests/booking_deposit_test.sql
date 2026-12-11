-- Tes DP (uang muka) booking online: pengaturan Owner, batas waktu bayar, konfirmasi manual,
-- potongan di kasir, kas laci shift, void, hangus & pengembalian.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_a uuid := gen_random_uuid(); u_k uuid := gen_random_uuid();
  d1 date := today_wib()::date + 1;
  r jsonb; rep jsonb; a appointments%rowtype; apt text; apt2 text; apt3 text; trx text; sh_a text; sh_k text;
begin
  insert into auth.users(id, email) values (u_o, 'do@t'), (u_a, 'da@t'), (u_k, 'dk@t');
  insert into profiles(id, name, email, role, status) values
    (u_o, 'Owner', 'do@t', 'owner', 'active'), (u_a, 'Dani', 'da@t', 'barber', 'active'),
    (u_k, 'Kasir', 'dk@t', 'admin', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role) values
    ('DP-A', u_a, 'Dani', 'percent', 40, 'available', 'barber'),
    ('DP-K', u_k, 'Kasir', 'percent', 0, 'available', 'cashier');
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time)
    select 'DP-A', g, true, '10:00', '18:00' from generate_series(0, 6) g;

  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform save_shop_settings('{"booking_auto_open":"true"}');

  -- 1. DP mati (bawaan): booking tanpa DP
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.headers', '{}', true);
  if (public_booking_options()->'dp'->>'enabled')::boolean then raise exception 'TES GAGAL 1: DP seharusnya mati bawaan'; end if;
  r := public_create_booking(jsonb_build_object('name', 'Tamu Nol', 'phone', '081200000001', 'service_id', 'SRV-001',
    'barber_id', 'DP-A', 'date', d1, 'time', '10:00'));
  if r ? 'dp_amount' then raise exception 'TES GAGAL 1: booking tanpa DP mengembalikan dp_amount'; end if;
  if (select dp_status from appointments where queue_number = r->>'code' and appointment_date = d1) <> 'none' then
    raise exception 'TES GAGAL 1: status DP seharusnya none';
  end if;

  -- 2. barber tidak boleh mengubah pengaturan; Owner menyalakan DP
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  begin
    perform save_shop_settings('{"dp_enabled":"true"}');
    raise exception 'TES GAGAL 2: barber bisa menyalakan DP';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform save_shop_settings('{"dp_enabled":"true","dp_amount":"20000","dp_high_price":"100000","dp_high_percent":"50","dp_hold_minutes":"30","dp_payment_info":"BCA 123"}');

  -- 3. nominal: flat 20.000; layanan >= 100.000 -> 50% dibulatkan ke atas per 1.000; tak melebihi harga
  if booking_dp_for(65000) <> 20000 then raise exception 'TES GAGAL 3: DP 65.000 = %', booking_dp_for(65000); end if;
  if booking_dp_for(150000) <> 75000 then raise exception 'TES GAGAL 3: DP 150.000 = %', booking_dp_for(150000); end if;
  if booking_dp_for(125000) <> 63000 then raise exception 'TES GAGAL 3: DP 125.000 = %', booking_dp_for(125000); end if;
  if booking_dp_for(15000) <> 15000 then raise exception 'TES GAGAL 3: DP melebihi harga'; end if;
  perform save_shop_settings('{"dp_amount":"abc"}');  -- isian rusak -> kembali ke bawaan
  if booking_dp_for(65000) <> 20000 then raise exception 'TES GAGAL 3: isian rusak tidak kembali ke bawaan'; end if;

  -- 4. booking dengan DP: menunggu bayar, ada batas waktu, info pembayaran ikut dikirim
  perform set_config('request.jwt.claims', '', true);
  r := public_create_booking(jsonb_build_object('name', 'Tamu Satu', 'phone', '081200000002', 'service_id', 'SRV-001',
    'barber_id', 'DP-A', 'date', d1, 'time', '11:00'));
  if (r->>'dp_amount')::numeric <> 20000 or r->>'payment_info' <> 'BCA 123' then raise exception 'TES GAGAL 4: hasil %', r; end if;
  select * into a from appointments where queue_number = r->>'code' and appointment_date = d1;
  apt := a.id;
  if a.dp_status <> 'unpaid' or a.dp_amount <> 20000 or a.dp_due_at < now() + interval '29 minutes' then
    raise exception 'TES GAGAL 4: data DP % % %', a.dp_status, a.dp_amount, a.dp_due_at;
  end if;

  -- 5. lewat batas waktu: jam kosong lagi, booking batal otomatis saat data dimuat
  r := public_create_booking(jsonb_build_object('name', 'Tamu Dua', 'phone', '081200000003', 'service_id', 'SRV-001',
    'barber_id', 'DP-A', 'date', d1, 'time', '12:00'));
  apt2 := (select id from appointments where queue_number = r->>'code' and appointment_date = d1);
  update appointments set dp_due_at = now() - interval '1 minute' where id = apt2;
  if not barber_can_take('DP-A', d1, '12:00', 30) then raise exception 'TES GAGAL 5: jam DP kedaluwarsa masih terkunci'; end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true);
  perform get_all_app_data();
  if (select status from appointments where id = apt2) <> 'cancelled' then raise exception 'TES GAGAL 5: booking kedaluwarsa tidak batal'; end if;
  begin
    perform update_booking_dp(apt2, 'paid', 'Transfer');
    raise exception 'TES GAGAL 5: DP booking batal masih bisa dikonfirmasi';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 6. barber tidak boleh mengonfirmasi DP; DP tunai butuh shift; kasir konfirmasi tunai -> masuk laci kasir
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  begin
    perform update_booking_dp(apt, 'paid', 'Transfer');
    raise exception 'TES GAGAL 6: barber bisa mengonfirmasi DP';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  sh_a := shift_open('{"opening_cash":0}')->>'id';
  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true);
  begin
    perform update_booking_dp(apt, 'paid', 'Tunai');
    raise exception 'TES GAGAL 6: DP tunai tanpa shift diterima';
  exception when others then
    if sqlerrm like 'TES GAGAL%' then raise; end if;
    if sqlerrm not like 'Buka shift dulu%' then raise exception 'TES GAGAL 6: pesan %', sqlerrm; end if;
  end;
  sh_k := shift_open('{"opening_cash":0}')->>'id';
  perform update_booking_dp(apt, 'paid', 'Tunai');
  select * into a from appointments where id = apt;
  if a.dp_status <> 'paid' or a.status <> 'confirmed' or a.dp_cash_shift_id <> sh_k then
    raise exception 'TES GAGAL 6: setelah bayar % % %', a.dp_status, a.status, a.dp_cash_shift_id;
  end if;
  if (shift_cash_summary(sh_k)->>'cash_sales')::numeric <> 20000 then
    raise exception 'TES GAGAL 6: DP tunai tidak masuk laci kasir: %', shift_cash_summary(sh_k);
  end if;

  -- 7. kasir: tagihan 65.000 dipotong DP 20.000 -> tunai cukup 45.000; pendapatan tetap 65.000
  begin
    perform create_transaction(jsonb_build_object('appointment_id', apt, 'payment_method', 'Tunai', 'cash_received', 44000,
      'items', jsonb_build_array(jsonb_build_object('item_type', 'service', 'item_id', 'SRV-001', 'item_name', 'Haircut',
        'barber_id', 'DP-A', 'qty', 1, 'unit_price', 65000))));
    raise exception 'TES GAGAL 7: tunai kurang diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  r := create_transaction(jsonb_build_object('appointment_id', apt, 'payment_method', 'Tunai', 'cash_received', 50000,
    'items', jsonb_build_array(jsonb_build_object('item_type', 'service', 'item_id', 'SRV-001', 'item_name', 'Haircut',
      'barber_id', 'DP-A', 'qty', 1, 'unit_price', 65000))));
  trx := r->'transaction'->>'id';
  if (r->'transaction'->>'total')::numeric <> 65000 or (r->'transaction'->>'dp_amount')::numeric <> 20000
     or (r->'transaction'->>'change_amount')::numeric <> 5000 then
    raise exception 'TES GAGAL 7: transaksi %', r->'transaction';
  end if;
  if (select dp_status from appointments where id = apt) <> 'used' then raise exception 'TES GAGAL 7: DP belum terpakai'; end if;
  if (select dp_shift_id from transactions where id = trx) <> sh_a then raise exception 'TES GAGAL 7: DP seharusnya mengurangi laci Dani'; end if;
  -- laci Dani hanya menerima 45.000 tunai; laci kasir 20.000 dari DP
  if (shift_cash_summary(sh_a)->>'cash_sales')::numeric <> 45000 then raise exception 'TES GAGAL 7: laci Dani %', shift_cash_summary(sh_a); end if;
  if (shift_cash_summary(sh_a)->>'total')::numeric <> 65000 then raise exception 'TES GAGAL 7: omzet Dani harus penuh 65.000'; end if;

  -- 8. void: DP kembali bisa dipakai
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform void_transaction(trx, 'salah input');
  if (select dp_status from appointments where id = apt) <> 'paid' then raise exception 'TES GAGAL 8: DP tidak kembali setelah void'; end if;
  if (shift_cash_summary(sh_a)->>'cash_sales')::numeric <> 0 then raise exception 'TES GAGAL 8: laci Dani setelah void %', shift_cash_summary(sh_a); end if;

  -- 9. tidak datang -> DP hangus; tanpa DP -> terkonfirmasi; refund tunai mengurangi laci
  perform update_booking_dp(apt, 'forfeit');
  select * into a from appointments where id = apt;
  if a.dp_status <> 'forfeited' or a.status <> 'skipped' then raise exception 'TES GAGAL 9: hangus % %', a.dp_status, a.status; end if;

  perform set_config('request.jwt.claims', '', true);
  r := public_create_booking(jsonb_build_object('name', 'Tamu Tiga', 'phone', '081200000004', 'service_id', 'SRV-001',
    'barber_id', 'DP-A', 'date', d1, 'time', '13:00'));
  apt3 := (select id from appointments where queue_number = r->>'code' and appointment_date = d1);
  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true);
  perform update_booking_dp(apt3, 'waive');
  if (select dp_status || '/' || status from appointments where id = apt3) <> 'waived/confirmed' then
    raise exception 'TES GAGAL 9: tanpa DP salah';
  end if;
  update appointments set dp_status = 'unpaid' where id = apt3;
  perform update_booking_dp(apt3, 'paid', 'Tunai');
  perform update_booking_dp(apt3, 'refund');
  select * into a from appointments where id = apt3;
  if a.dp_status <> 'refunded' or a.status <> 'cancelled' then raise exception 'TES GAGAL 9: refund % %', a.dp_status, a.status; end if;
  -- laci kasir: +20.000 (apt) +20.000 (apt3) -20.000 (refund apt3) = 20.000
  if (shift_cash_summary(sh_k)->>'cash_sales')::numeric <> 20000 then raise exception 'TES GAGAL 9: laci kasir %', shift_cash_summary(sh_k); end if;

  -- 10. Owner mematikan DP -> booking baru tanpa DP lagi
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform save_shop_settings('{"dp_enabled":"false"}');
  perform set_config('request.jwt.claims', '', true);
  r := public_create_booking(jsonb_build_object('name', 'Tamu Empat', 'phone', '081200000005', 'service_id', 'SRV-001',
    'barber_id', 'DP-A', 'date', d1, 'time', '14:00'));
  if r ? 'dp_amount' then raise exception 'TES GAGAL 10: DP masih aktif setelah dimatikan'; end if;

  raise notice 'Tes DP booking: SEMUA LULUS';
end $test$;
