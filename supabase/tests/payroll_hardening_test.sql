-- Tes perbaikan gaji & komisi: kunci pembayaran, akses manajer/kasir, riwayat gaji per bulan, bulan mulai kerja, dan bon.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_m uuid := gen_random_uuid(); u_k uuid := gen_random_uuid(); u_b uuid := gen_random_uuid();
  v_m text := left(today_wib(), 7); v_prev text := to_char(to_date(left(today_wib(), 7), 'YYYY-MM') - 1, 'YYYY-MM');
  g jsonb; r jsonb; n numeric; q text; pid text;
begin
  insert into branches(id, name, address, phone, is_active) values ('PH-X', 'X', '', '', true), ('PH-Y', 'Y', '', '', true);
  insert into auth.users(id, email) values (u_o, 'pho@t'), (u_m, 'phm@t'), (u_k, 'phk@t'), (u_b, 'phb@t');
  insert into profiles(id, name, email, role, status) values (u_o, 'O', 'pho@t', 'owner', 'active'), (u_m, 'M', 'phm@t', 'manager', 'active'),
    (u_k, 'K', 'phk@t', 'admin', 'active'), (u_b, 'B', 'phb@t', 'barber', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, staff_role, branch_id, base_salary, start_month) values
    ('PH-M', u_m, 'M', 'percent', 0, 'manager', 'PH-X', 3000000, v_prev), ('PH-K', u_k, 'K', 'percent', 0, 'cashier', 'PH-X', 2000000, v_prev),
    ('PH-B', u_b, 'B', 'percent', 40, 'barber', 'PH-X', 1000000, v_prev), ('PH-Y1', null, 'Y1', 'percent', 40, 'barber', 'PH-Y', 1000000, v_prev),
    ('PH-N', null, 'Baru', 'percent', 40, 'barber', 'PH-X', 900000, null);

  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  -- 1. riwayat gaji: bulan lama tidak berubah
  perform create_commission_payout(jsonb_build_object('barber_id', 'PH-B', 'period_month', v_prev, 'base_salary', 1000000));
  perform save_barber('{"id":"PH-B","name":"B","commission_value":40,"base_salary":1500000,"branch_id":"PH-X"}');
  if (payroll_calc('PH-B', v_prev)->>'remaining')::numeric <> 0 or (payroll_calc('PH-B', v_m)->>'base_salary')::numeric <> 1500000 then
    raise exception 'TES GAGAL 1: % / %', payroll_calc('PH-B', v_prev)->>'remaining', payroll_calc('PH-B', v_m)->>'base_salary'; end if;
  perform save_barber(jsonb_build_object('id', 'PH-B', 'name', 'B', 'commission_value', 40, 'base_salary', 1200000, 'branch_id', 'PH-X', 'pay_month', v_prev));
  if (payroll_calc('PH-B', v_prev)->>'base_salary')::numeric <> 1200000 or (payroll_calc('PH-B', v_m)->>'base_salary')::numeric <> 1200000
     or (payroll_calc('PH-B', '2020-01')->>'base_salary')::numeric <> 0 then raise exception 'TES GAGAL 1b'; end if;
  update barbers set base_salary = 1300000 where id = 'PH-B';  -- bulan berlaku sebelumnya tidak terbawa
  if (payroll_calc('PH-B', v_prev)->>'base_salary')::numeric <> 1200000 then raise exception 'TES GAGAL 1c'; end if;

  -- 2. bulan mulai kerja
  if (payroll_calc('PH-N', v_prev)->>'total')::numeric <> 0 or (payroll_calc('PH-N', v_m)->>'total')::numeric <> 900000 then raise exception 'TES GAGAL 2'; end if;
  if exists (select 1 from jsonb_array_elements(payroll_rows(v_prev)) where value->>'barber_id' = 'PH-N') then raise exception 'TES GAGAL 2: staf baru muncul di bulan lama'; end if;

  -- 3. pembayaran: ganda ditolak, bulan wajib
  perform create_commission_payout(jsonb_build_object('barber_id', 'PH-Y1', 'period_month', v_m, 'base_salary', 1000000, 'status', 'unpaid', 'branch_id', 'PH-Y'));
  select id into pid from commission_payouts where barber_id = 'PH-Y1';
  begin
    perform create_commission_payout(jsonb_build_object('barber_id', 'PH-Y1', 'period_month', v_m, 'base_salary', 1000000, 'branch_id', 'PH-Y'));
    raise exception 'TES GAGAL 3: ganda';
  exception when others then if sqlerrm not like 'Pencairan melebihi%' then raise; end if; end;

  -- 4. manajer
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  foreach q in array array[
    format($q$select create_commission_payout('{"barber_id":"PH-M","period_month":"%s","base_salary":1000}')$q$, v_m),
    $q$select create_commission_payout('{"barber_id":"PH-Y1","period_label":"x","base_salary":99000000}')$q$,
    format($q$select mark_payout_paid('%s')$q$, pid),
    $q$select save_barber('{"id":"PH-M","name":"M","commission_value":0,"base_salary":9000000}')$q$] loop
    begin execute q; raise exception 'TES GAGAL 4: lolos %', q;
    exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if; end;
  end loop;
  perform create_commission_payout(jsonb_build_object('barber_id', 'PH-K', 'period_month', v_m, 'base_salary', 500000, 'status', 'unpaid'));
  perform mark_payout_paid((select id from commission_payouts where barber_id = 'PH-K'));
  if not exists (select 1 from activity_logs where action = 'PAYROLL_PAID') then raise exception 'TES GAGAL 4: log'; end if;

  -- 5. kasir hanya menerima catatan gajinya sendiri
  perform set_config('request.jwt.claims', json_build_object('sub', u_k)::text, true);
  g := get_all_app_data();
  if (select count(*) from jsonb_array_elements(g->'commissionPayouts') where value->>'barber_id' <> 'PH-K') > 0
     or jsonb_array_length(g->'commissionPayouts') <> 1 or g->>'activityLogs' ~ 'PAYROLL_|BARBER_PAY' then raise exception 'TES GAGAL 5'; end if;

  -- 6. bon di satu cabang dipotong dari gabungan dua cabang; sisanya pindah ke bulan berikutnya
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  insert into barbers(id, name, commission_type, commission_value, staff_role, branch_id, base_salary, start_month) values ('PH-Z', 'Z', 'percent', 40, 'barber', 'PH-Y', 1000000, '2027-01');
  insert into barber_shifts(id, barber_id, branch_id, shift_date, opened_at, closed_at, duration_minutes) values
    ('PH-S1', 'PH-Z', 'PH-Y', '2027-01-04', now(), now(), 480), ('PH-S2', 'PH-Z', 'PH-X', '2027-01-05', now(), now(), 480);
  insert into employee_advances(id, barber_id, branch_id, amount, advance_date, deduct_month, notes, recorded_by) values ('PH-A', 'PH-Z', 'PH-X', 800000, '2027-01-05', '2027-01', '', u_o);
  r := payroll_split('PH-Z', '2027-01');
  select sum((value->>'remaining')::numeric) into n from jsonb_array_elements(r);
  if n <> 200000 or (select sum((value->>'advance')::numeric) from jsonb_array_elements(r)) <> 800000
     or (select sum((value->>'advance_excess')::numeric) from jsonb_array_elements(r)) <> 0 then raise exception 'TES GAGAL 6: %', r; end if;
  update employee_advances set amount = 2500000 where id = 'PH-A';
  r := payroll_split('PH-Z', '2027-01');
  if (select sum((value->>'advance_excess')::numeric) from jsonb_array_elements(r)) <> 1500000 or (select sum((value->>'net_total')::numeric) from jsonb_array_elements(r)) <> 0
    then raise exception 'TES GAGAL 6b: %', r; end if;
  if (payroll_calc('PH-Z', '2027-02')->>'remaining')::numeric <> 0 or (payroll_calc('PH-Z', '2027-03')->>'advance_carry')::numeric <> 500000
     or (payroll_calc('PH-Z', '2027-03')->>'remaining')::numeric <> 500000 or (payroll_calc('PH-Z', '2027-04')->>'advance')::numeric <> 0 then
    raise exception 'TES GAGAL 6c: %', payroll_calc('PH-Z', '2027-03'); end if;
  -- satu cabang terlanjur dibayar lebih: sisa cabang lain dibatasi sisa gabungan
  update employee_advances set amount = 300000 where id = 'PH-A';
  insert into commission_payouts(id, barber_id, period_label, period_month, base_salary, total_paid, status, branch_id) values ('PH-P', 'PH-Z', 'x', '2027-01', 500000, 500000, 'paid', 'PH-X');
  select sum((value->>'remaining')::numeric) into n from jsonb_array_elements(payroll_split('PH-Z', '2027-01'));
  if n <> 200000 then raise exception 'TES GAGAL 6d: %', n; end if;

  -- 7. jumlah layanan memakai qty
  insert into transactions(id, invoice_no, cashier_id, subtotal, total, payment_method, status, created_at, branch_id) values ('PH-T', 'INV-PH', u_o, 150000, 150000, 'QRIS', 'paid', v_m || '-01 10:00:00', 'PH-X');
  insert into transaction_items(id, transaction_id, item_type, item_id, item_name, barber_id, qty, unit_price, subtotal, commission_amount) values ('PH-I', 'PH-T', 'service', 'SRV-001', 'Haircut', 'PH-B', 3, 50000, 150000, 60000);
  if (payroll_calc('PH-B', v_m)->>'service_count')::int <> 3 then raise exception 'TES GAGAL 7'; end if;

  -- 8. fungsi pembantu tidak bisa dipanggil langsung
  if has_function_privilege('authenticated', 'barber_start_month(text)', 'execute') or has_function_privilege('anon', 'payout_guard(text)', 'execute')
     or has_table_privilege('authenticated', 'barber_pay_rates', 'select') then raise exception 'TES GAGAL 8'; end if;
  raise notice 'Tes perbaikan gaji & komisi: SEMUA LULUS';
end $test$;
