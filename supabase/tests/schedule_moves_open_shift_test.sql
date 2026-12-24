-- Tes: mengubah cabang di jadwal hari ini memindahkan shift yang sedang terbuka (bila belum ada transaksi).
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_b uuid := gen_random_uuid();
  v_dow int := extract(dow from (now() at time zone 'Asia/Jakarta'))::int;
  sh text; r jsonb;
begin
  insert into branches(id, name, address, phone, is_active) values
    ('MS-X', 'Cabang X', '', '', true), ('MS-Y', 'Cabang Y', '', '', true);
  insert into auth.users(id, email) values (u_o, 'mso@t'), (u_b, 'msb@t');
  insert into profiles(id, name, email, role, status) values
    (u_o, 'Owner', 'mso@t', 'owner', 'active'), (u_b, 'Rudi', 'msb@t', 'barber', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id) values
    ('MS-B', u_b, 'Rudi', 'percent', 40, 'available', 'barber', 'MS-Y');
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, branch_id)
    values ('MS-B', v_dow, true, '00:00', '23:59', 'MS-Y');

  -- barber membuka shift di Y (sesuai jadwal saat itu)
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  sh := shift_open('{"opening_cash":0}')->>'id';
  if (select branch_id from barber_shifts where id = sh) <> 'MS-Y' then raise exception 'TES GAGAL 0'; end if;

  -- 1. Owner mengubah jadwal hari ini ke X: shift ikut pindah, cabang tugas ikut
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  r := save_barber_schedule(jsonb_build_object('barber_id', 'MS-B', 'days', jsonb_build_array(
    jsonb_build_object('weekday', v_dow, 'is_working', true, 'start_time', '00:00', 'end_time', '23:59', 'branch_id', 'MS-X'))));
  if (select branch_id from barber_shifts where id = sh) <> 'MS-X' then raise exception 'TES GAGAL 1: shift tidak pindah'; end if;
  if r->>'message' not like '%ikut dipindah%' then raise exception 'TES GAGAL 1: pesan %', r->>'message'; end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  if my_work_branch() <> 'MS-X' then raise exception 'TES GAGAL 1: cabang tugas %', my_work_branch(); end if;

  -- 2. sudah ada transaksi: shift tidak dipindah, Owner diperingatkan
  update services set price = 50000 where id = 'SRV-001';
  perform create_transaction(('{"payment_method":"QRIS","items":[{"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"MS-B","qty":1,"unit_price":50000}]}')::jsonb);
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  r := save_barber_schedule(jsonb_build_object('barber_id', 'MS-B', 'days', jsonb_build_array(
    jsonb_build_object('weekday', v_dow, 'is_working', true, 'start_time', '00:00', 'end_time', '23:59', 'branch_id', 'MS-Y'))));
  if (select branch_id from barber_shifts where id = sh) <> 'MS-X' then raise exception 'TES GAGAL 2: shift bertransaksi ikut pindah'; end if;
  if r->>'message' not like '%Perhatian%' then raise exception 'TES GAGAL 2: pesan %', r->>'message'; end if;

  -- 3. simpan jadwal tanpa perubahan cabang: pesan biasa
  r := save_barber_schedule(jsonb_build_object('barber_id', 'MS-B', 'days', jsonb_build_array(
    jsonb_build_object('weekday', (v_dow + 1) % 7, 'is_working', false, 'start_time', '00:00', 'end_time', '23:59', 'branch_id', ''))));
  if r->>'message' not like '%Perhatian%' then raise exception 'TES GAGAL 3: peringatan seharusnya tetap muncul selama shift berbeda'; end if;
  raise notice 'Tes shift ikut jadwal: SEMUA LULUS';
end $test$;
