-- Tes cabang tugas hari ini mengikuti jadwal Owner.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_b uuid := gen_random_uuid(); u_m uuid := gen_random_uuid();
  v_dow int := extract(dow from (now() at time zone 'Asia/Jakarta'))::int;
  r jsonb; t_x text; t_y text; v_items text;
begin
  insert into branches(id, name, address, phone, is_active) values
    ('WB-X', 'Cabang X', '', '', true), ('WB-Y', 'Cabang Y', '', '', true);
  insert into auth.users(id, email) values (u_b, 'wb@t'), (u_m, 'wm@t');
  insert into profiles(id, name, email, role, status) values
    (u_b, 'Bima', 'wb@t', 'barber', 'active'), (u_m, 'Mira', 'wm@t', 'manager', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id) values
    ('WB-B', u_b, 'Bima', 'percent', 40, 'available', 'barber', 'WB-X'),
    ('WB-M', u_m, 'Mira', 'percent', 40, 'available', 'manager', 'WB-X');
  update services set price = 50000 where id = 'SRV-001';
  v_items := '[{"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"WB-B","qty":1,"unit_price":50000}]';

  -- 1. tanpa jadwal: cabang asal
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  if my_work_branch() is distinct from 'WB-X' then raise exception 'TES GAGAL 1: %', my_work_branch(); end if;

  -- 2. transaksi Bima di cabang asal X (jadwal hari ini X)
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, branch_id)
    values ('WB-B', v_dow, true, '10:00', '21:00', 'WB-X');
  perform shift_open('{"opening_cash":0}');
  t_x := create_transaction(('{"payment_method":"QRIS","items":' || v_items || '}')::jsonb)->'transaction'->>'id';
  if (select branch_id from transactions where id = t_x) <> 'WB-X' then raise exception 'TES GAGAL 2: cabang transaksi X'; end if;
  perform shift_close('{"closing_cash":0}');

  -- 3. Owner menjadwalkan Bima hari ini di Y: cabang tugas = Y, cabang asal tetap X
  update barber_schedules set branch_id = 'WB-Y' where barber_id = 'WB-B' and weekday = v_dow;
  if my_work_branch() is distinct from 'WB-Y' then raise exception 'TES GAGAL 3: %', my_work_branch(); end if;
  r := get_my_profile();
  if r->>'branchId' <> 'WB-Y' or r->>'homeBranchId' <> 'WB-X' then raise exception 'TES GAGAL 3: profil %', r; end if;

  -- 4. shift & transaksi tercatat di Y
  perform shift_open('{"opening_cash":0}');
  t_y := create_transaction(('{"payment_method":"QRIS","items":' || v_items || '}')::jsonb)->'transaction'->>'id';
  if (select branch_id from transactions where id = t_y) <> 'WB-Y' then raise exception 'TES GAGAL 4: cabang transaksi Y'; end if;

  -- 5. data aplikasi Bima: cabang tugas Y, dan transaksi miliknya di X & Y tetap tampil
  r := get_all_app_data();
  if r->>'myBranchId' <> 'WB-Y' or r->>'homeBranchId' <> 'WB-X' then raise exception 'TES GAGAL 5: cabang %/%', r->>'myBranchId', r->>'homeBranchId'; end if;
  if not (r->'transactions' @> jsonb_build_array(jsonb_build_object('id', t_x)) and r->'transactions' @> jsonb_build_array(jsonb_build_object('id', t_y))) then
    raise exception 'TES GAGAL 5: transaksi milik sendiri hilang';
  end if;
  if (select count(*) from jsonb_array_elements(r->'transactionItems') i where i->>'transaction_id' in (t_x, t_y)) <> 2 then
    raise exception 'TES GAGAL 5: item transaksi milik sendiri hilang';
  end if;
  if get_live_updates()->>'myBranchId' <> 'WB-Y' then raise exception 'TES GAGAL 5: pembaruan berkala'; end if;

  -- 6. shift terbuka menang atas jadwal (mis. jadwal diubah setelah shift dibuka)
  update barber_schedules set branch_id = 'WB-X' where barber_id = 'WB-B' and weekday = v_dow;
  if my_work_branch() is distinct from 'WB-Y' then raise exception 'TES GAGAL 6: %', my_work_branch(); end if;
  perform shift_close('{"closing_cash":0}');
  if my_work_branch() is distinct from 'WB-X' then raise exception 'TES GAGAL 6b: %', my_work_branch(); end if;

  -- 7. hari libur: cabang asal
  update barber_schedules set is_working = false, branch_id = 'WB-Y' where barber_id = 'WB-B' and weekday = v_dow;
  if my_work_branch() is distinct from 'WB-X' then raise exception 'TES GAGAL 7: %', my_work_branch(); end if;

  -- 8. Manajer Mira (asal X) dijadwalkan di Y: melihat transaksi Y, bukan transaksi X orang lain
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, branch_id)
    values ('WB-M', v_dow, true, '10:00', '21:00', 'WB-Y');
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  r := get_all_app_data();
  if r->>'myBranchId' <> 'WB-Y' then raise exception 'TES GAGAL 8: cabang %', r->>'myBranchId'; end if;
  if not (r->'transactions' @> jsonb_build_array(jsonb_build_object('id', t_y))) then raise exception 'TES GAGAL 8: transaksi Y tidak tampil'; end if;
  if r->'transactions' @> jsonb_build_array(jsonb_build_object('id', t_x)) then raise exception 'TES GAGAL 8: transaksi X ikut tampil'; end if;

  -- 9. Owner: semua cabang
  update profiles set role = 'owner' where id = u_m;
  if my_work_branch() is not null then raise exception 'TES GAGAL 9'; end if;
  raise notice 'Tes cabang tugas: SEMUA LULUS';
end $test$;
