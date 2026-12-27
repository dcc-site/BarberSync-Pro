-- Tes gaji harian per staf: nominal sendiri / ikut toko / nol, riwayat per bulan, per cabang, akses.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_m uuid := gen_random_uuid(); u_a uuid := gen_random_uuid(); u_b uuid := gen_random_uuid();
  m1 text := '2025-03'; m2 text := '2025-04'; r jsonb; x text; q text;
begin
  insert into branches(id, name, address, phone, is_active) values ('GH-X', 'X', '', '', true), ('GH-Y', 'Y', '', '', true);
  insert into auth.users(id, email) values (u_o, 'gho@t'), (u_m, 'ghm@t'), (u_a, 'gha@t'), (u_b, 'ghb@t');
  insert into profiles(id, name, email, role, status) values (u_o, 'O', 'gho@t', 'owner', 'active'), (u_m, 'M', 'ghm@t', 'manager', 'active'),
    (u_a, 'A', 'gha@t', 'barber', 'active'), (u_b, 'B', 'ghb@t', 'barber', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, staff_role, branch_id, start_month) values
    ('GH-M', u_m, 'M', 'percent', 0, 'manager', 'GH-X', m1), ('GH-A', u_a, 'A', 'percent', 40, 'barber', 'GH-X', m1),
    ('GH-B', u_b, 'B', 'percent', 40, 'barber', 'GH-X', m1), ('GH-C', null, 'C', 'percent', 40, 'barber', 'GH-X', m1);
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform save_attendance_settings(attendance_settings() || '{"enabled":true,"daily_allowance":10000}');
  -- 2 hari tepat waktu tiap bulan; A bertugas di cabang Y pada hari kedua
  foreach x in array array['GH-A', 'GH-B', 'GH-C'] loop
    foreach q in array array[m1 || '-03', m1 || '-04', m2 || '-03', m2 || '-04'] loop
      perform save_barber_roster(jsonb_build_object('barber_id', x, 'days', jsonb_build_array(jsonb_build_object('date', q, 'kind', 'shift', 'shift_code', 'S1'))));
      insert into barber_shifts(id, barber_id, branch_id, shift_date, opened_at, closed_at, duration_minutes)
      values (x || q, x, case when x = 'GH-A' and q like '%-04' then 'GH-Y' else 'GH-X' end, q::date,
              (q || ' 10:00')::timestamp at time zone 'Asia/Jakarta', (q || ' 21:00')::timestamp at time zone 'Asia/Jakarta', 660);
    end loop;
  end loop;

  -- 1. belum diisi: ikut nominal toko
  if (payroll_calc('GH-A', m1)->>'allowance')::numeric <> 20000 then raise exception 'TES GAGAL 1'; end if;

  -- 2. nominal sendiri mulai bulan kedua; bulan lama tetap; 0 = tidak dapat; staf lain ikut toko
  perform save_barber(jsonb_build_object('id', 'GH-A', 'user_id', u_a, 'name', 'A', 'commission_value', 40, 'branch_id', 'GH-X', 'daily_allowance', 75000, 'pay_month', m2));
  perform save_barber(jsonb_build_object('id', 'GH-B', 'user_id', u_b, 'name', 'B', 'commission_value', 40, 'branch_id', 'GH-X', 'daily_allowance', 0, 'pay_month', m2));
  if (payroll_calc('GH-A', m1)->>'allowance')::numeric <> 20000 or (payroll_calc('GH-A', m2)->>'allowance')::numeric <> 150000
     or (payroll_calc('GH-B', m2)->>'allowance')::numeric <> 0 or (payroll_calc('GH-C', m2)->>'allowance')::numeric <> 20000 then
    raise exception 'TES GAGAL 2: % % % %', payroll_calc('GH-A', m1)->'allowance', payroll_calc('GH-A', m2)->'allowance', payroll_calc('GH-B', m2)->'allowance', payroll_calc('GH-C', m2)->'allowance';
  end if;

  -- 3. per cabang mengikuti cabang tugas hari itu
  r := payroll_split('GH-A', m2);
  if (select count(*) from jsonb_array_elements(r) v where v->>'branch_id' in ('GH-X', 'GH-Y') and (v->>'allowance')::numeric = 75000) <> 2 then
    raise exception 'TES GAGAL 3: %', r; end if;

  -- 4. rekap absensi mengirim nominal staf
  if (attendance_month(m2, 'GH-A')->'barbers'->0->>'daily_allowance')::numeric <> 75000
     or (attendance_month(m1, 'GH-A')->'barbers'->0->>'daily_allowance')::numeric <> 10000 then raise exception 'TES GAGAL 4'; end if;

  -- 5. aplikasi lama (tanpa daily_allowance) tidak menghapus nilai; dikosongkan = kembali ikut toko, bulan lama tetap
  perform save_barber(jsonb_build_object('id', 'GH-A', 'user_id', u_a, 'name', 'A', 'commission_value', 40, 'branch_id', 'GH-X'));
  if (select daily_allowance from barbers where id = 'GH-A') is distinct from 75000 then raise exception 'TES GAGAL 5'; end if;
  perform save_barber(jsonb_build_object('id', 'GH-A', 'user_id', u_a, 'name', 'A', 'commission_value', 40, 'branch_id', 'GH-X', 'daily_allowance', ''));
  if barber_daily_allowance('GH-A', left(today_wib(), 7)) <> 10000 or barber_daily_allowance('GH-A', m2) <> 75000 then raise exception 'TES GAGAL 5b'; end if;

  -- 6. nilai tidak wajar ditolak; staf baru langsung memakai nominalnya
  foreach q in array array['-1', '10000001'] loop
    begin
      perform save_barber(jsonb_build_object('id', 'GH-C', 'name', 'C', 'daily_allowance', q));
      raise exception 'TES GAGAL 6: % diterima', q;
    exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
    end;
  end loop;
  insert into barbers(id, name, daily_allowance) values ('GH-N', 'N', 60000);
  if barber_daily_allowance('GH-N', m1) <> 60000 then raise exception 'TES GAGAL 6b'; end if;

  -- 7. manajer tidak bisa mengubah gaji hariannya sendiri
  insert into user_permissions(user_id, allowed_modules) values (u_m, 'barbers') on conflict (user_id) do update set allowed_modules = 'barbers';
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  begin
    perform save_barber(jsonb_build_object('id', 'GH-M', 'user_id', u_m, 'name', 'M', 'staff_role', 'manager', 'commission_value', 0, 'daily_allowance', 500000));
    raise exception 'TES GAGAL 7';
  exception when others then if sqlerrm not like 'Gaji, komisi%' then raise; end if;
  end;

  -- 8. barber hanya melihat gaji hariannya sendiri
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  r := get_all_app_data()->'barbers';
  if exists (select 1 from jsonb_array_elements(r) v where v->>'id' <> 'GH-B' and v ? 'daily_allowance')
     or not exists (select 1 from jsonb_array_elements(r) v where v->>'id' = 'GH-B' and v ? 'daily_allowance') then
    raise exception 'TES GAGAL 8'; end if;
  if has_function_privilege('authenticated', 'barber_daily_allowance(text,text)', 'execute') then raise exception 'TES GAGAL 8b'; end if;
  raise notice 'Tes gaji harian per staf: SEMUA LULUS';
end $test$;
