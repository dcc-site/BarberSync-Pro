-- Tes gaji per cabang untuk staf yang bertugas di beberapa cabang.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_b uuid := gen_random_uuid();
  v_dow int := extract(dow from (now() at time zone 'Asia/Jakarta'))::int;
  v_today date := today_wib()::date;
  v_month text := left(today_wib(), 7);
  v_items text; g jsonb; rows jsonb; rx jsonb; ry jsonb; d1 date; d2 date; k text;
begin
  insert into branches(id, name, address, phone, is_active) values
    ('PB-X', 'Cabang X', '', '', true), ('PB-Y', 'Cabang Y', '', '', true);
  insert into auth.users(id, email) values (u_o, 'po@t'), (u_b, 'pbb@t');
  insert into profiles(id, name, email, role, status) values
    (u_o, 'Owner', 'po@t', 'owner', 'active'), (u_b, 'Bima', 'pbb@t', 'barber', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id,
                      base_salary, salary_protection, bonus_amount, bonus_type, bonus_target) values
    ('PB-B', u_b, 'Bima', 'percent', 40, 'available', 'barber', 'PB-X', 1000000, 500000, 30000, 'fixed', 0);
  insert into payroll_protection(barber_id, period_month, eligible) values ('PB-B', v_month, true);
  v_items := '[{"item_type":"service","item_id":"SRV-001","item_name":"Haircut","barber_id":"PB-B","qty":1,"unit_price":';

  -- transaksi di X lalu di Y (hari ini), mengikuti jadwal
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, branch_id)
    values ('PB-B', v_dow, true, '00:00', '23:59', 'PB-X');
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  perform shift_open('{"opening_cash":0}');
  update services set price = 100000 where id = 'SRV-001';
  perform create_transaction(('{"payment_method":"QRIS","items":' || v_items || '100000}]}')::jsonb);
  perform shift_close('{"closing_cash":0}');
  update barber_schedules set branch_id = 'PB-Y' where barber_id = 'PB-B' and weekday = v_dow;
  perform shift_open('{"opening_cash":0}');
  update services set price = 50000 where id = 'SRV-001';
  perform create_transaction(('{"payment_method":"QRIS","items":' || v_items || '50000}]}')::jsonb);
  perform shift_close('{"closing_cash":0}');
  -- dua hari lain di X bulan ini -> hari shift: X 3, Y 1
  select min(x), max(x) into d1, d2 from (
    select (date_trunc('month', v_today) + (n || ' day')::interval)::date x from generate_series(0, 27) n
     where (date_trunc('month', v_today) + (n || ' day')::interval)::date <> v_today order by 1 limit 2) s;
  insert into barber_shifts(id, barber_id, branch_id, shift_date, opened_at, closed_at, duration_minutes) values
    ('PB-S1', 'PB-B', 'PB-X', d1, now(), now(), 480), ('PB-S2', 'PB-B', 'PB-X', d2, now(), now(), 480);
  -- bon dicatat di cabang Y
  insert into employee_advances(id, barber_id, branch_id, amount, advance_date, deduct_month, notes, recorded_by)
    values ('PB-A1', 'PB-B', 'PB-Y', 20000, v_today, v_month, '', u_o);

  g := payroll_calc('PB-B', v_month);
  rows := payroll_split('PB-B', v_month);
  if jsonb_array_length(rows) <> 2 then raise exception 'TES GAGAL 1: jumlah baris %', rows; end if;
  select value into rx from jsonb_array_elements(rows) where value->>'branch_id' = 'PB-X';
  select value into ry from jsonb_array_elements(rows) where value->>'branch_id' = 'PB-Y';
  if rows->0->>'branch_id' <> 'PB-X' then raise exception 'TES GAGAL 1: cabang utama seharusnya di urutan pertama'; end if;

  -- 2. komisi per cabang dari transaksi di cabang itu
  if (rx->>'commission')::numeric <> (select sum(i.commission_amount) from transaction_items i join transactions t on t.id = i.transaction_id where i.barber_id = 'PB-B' and t.branch_id = 'PB-X')
     or (ry->>'commission')::numeric <> (select sum(i.commission_amount) from transaction_items i join transactions t on t.id = i.transaction_id where i.barber_id = 'PB-B' and t.branch_id = 'PB-Y') then
    raise exception 'TES GAGAL 2: komisi per cabang X % Y %', rx->>'commission', ry->>'commission';
  end if;

  -- 3. gaji pokok sesuai hari shift (X 3 hari, Y 1 hari)
  if (rx->>'shift_days')::int <> 3 or (ry->>'shift_days')::int <> 1 then raise exception 'TES GAGAL 3: hari shift X % Y %', rx->>'shift_days', ry->>'shift_days'; end if;
  if (rx->>'base_salary')::numeric <> 750000 or (ry->>'base_salary')::numeric <> 250000 then
    raise exception 'TES GAGAL 3: gaji pokok X % Y %', rx->>'base_salary', ry->>'base_salary';
  end if;

  -- 4. proteksi & bonus dari total gabungan, dibagi sesuai porsi omzet
  if (g->>'protection')::numeric <= 0 or (g->>'bonus')::numeric <> 30000 then raise exception 'TES GAGAL 4: gabungan %', g; end if;
  if (ry->>'bonus')::numeric <> round(30000 * (ry->>'service_revenue')::numeric / (g->>'service_revenue')::numeric) then
    raise exception 'TES GAGAL 4: bonus Y %', ry->>'bonus';
  end if;
  foreach k in array array['base_salary','commission','protection','bonus','total'] loop
    if (rx->>k)::numeric + (ry->>k)::numeric <> (g->>k)::numeric then
      raise exception 'TES GAGAL 4: jumlah % per cabang % + % <> %', k, rx->>k, ry->>k, g->>k;
    end if;
  end loop;

  -- 5. bon dipotong di cabang tempat dicatat
  if (ry->>'advance')::numeric <> 20000 or (rx->>'advance')::numeric <> 0 then raise exception 'TES GAGAL 5: bon X % Y %', rx->>'advance', ry->>'advance'; end if;
  if (ry->>'net_total')::numeric <> (ry->>'total')::numeric - 20000 then raise exception 'TES GAGAL 5: gaji bersih Y'; end if;

  -- 6. pembayaran per cabang
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  begin
    perform create_commission_payout(jsonb_build_object('barber_id', 'PB-B', 'period_month', v_month, 'branch_id', 'PB-Y',
      'base_salary', (ry->>'remaining')::numeric + 1000));
    raise exception 'TES GAGAL 6: pembayaran melebihi sisa cabang Y diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform create_commission_payout(jsonb_build_object('barber_id', 'PB-B', 'period_month', v_month, 'branch_id', 'PB-Y',
    'base_salary', (ry->>'remaining_base')::numeric, 'total_commission', (ry->>'remaining')::numeric - (ry->>'remaining_base')::numeric));
  if (select branch_id from commission_payouts where barber_id = 'PB-B') <> 'PB-Y' then raise exception 'TES GAGAL 6: cabang pembayaran'; end if;
  rows := payroll_split('PB-B', v_month);
  select value into rx from jsonb_array_elements(rows) where value->>'branch_id' = 'PB-X';
  select value into ry from jsonb_array_elements(rows) where value->>'branch_id' = 'PB-Y';
  if (ry->>'remaining')::numeric <> 0 or (rx->>'paid')::numeric <> 0 or (rx->>'remaining')::numeric <> (rx->>'net_total')::numeric then
    raise exception 'TES GAGAL 6: sisa X % Y %', rx->>'remaining', ry->>'remaining';
  end if;
  begin
    perform create_commission_payout(jsonb_build_object('barber_id', 'PB-B', 'period_month', v_month, 'branch_id', 'BRC-001', 'base_salary', 1000));
    raise exception 'TES GAGAL 6: pembayaran di cabang tanpa gaji diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 7. daftar gaji Owner: dua baris untuk Bima
  if (select count(*) from jsonb_array_elements(payroll_rows(v_month)) x where x->>'barber_id' = 'PB-B') <> 2 then
    raise exception 'TES GAGAL 7: daftar gaji';
  end if;
  raise notice 'Tes gaji per cabang: SEMUA LULUS';
end $test$;
