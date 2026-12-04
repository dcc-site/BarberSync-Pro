-- Tes Bon (kasbon) karyawan.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_a uuid := gen_random_uuid(); u_m uuid := gen_random_uuid();
  v_month text := to_char(today_wib()::date, 'YYYY-MM');
  v_next text := to_char(today_wib()::date + interval '1 month', 'YYYY-MM');
  r jsonb; v_id text; v_id2 text;
begin
  insert into branches(id, name, address, phone, is_active) values ('BRC-A2', 'Cabang Dua', 'Jl. Dua', '0', true);
  insert into auth.users(id, email) values (u_o, 'ao@t'), (u_a, 'aa@t'), (u_m, 'am@t');
  insert into profiles(id, name, email, role, status) values
    (u_o, 'Owner', 'ao@t', 'owner', 'active'), (u_a, 'Andi', 'aa@t', 'barber', 'active'), (u_m, 'Mira', 'am@t', 'manager', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id, base_salary) values
    ('AB-A', u_a, 'Andi', 'percent', 40, 'available', 'barber', 'BRC-001', 1000000),
    ('AB-B', null, 'Bima', 'percent', 40, 'available', 'barber', 'BRC-A2', 500000),
    ('AB-M', u_m, 'Mira', 'percent', 0, 'available', 'barber', 'BRC-001', 0);
  insert into user_permissions(user_id, allowed_modules) values (u_m, 'dashboard,commissions,advances');

  -- 1. barber tidak boleh mencatat bon
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  begin
    perform save_employee_advance(jsonb_build_object('barber_id', 'AB-A', 'amount', 50000));
    raise exception 'TES GAGAL 1: barber bisa mencatat bon';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 2. owner mencatat bon Andi -> gaji bulan ini terpotong
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  begin
    perform save_employee_advance(jsonb_build_object('barber_id', 'AB-A', 'amount', 0));
    raise exception 'TES GAGAL 2: bon 0 seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  v_id := save_employee_advance(jsonb_build_object('barber_id', 'AB-A', 'amount', 200000, 'notes', 'Keperluan keluarga'))->>'id';
  r := payroll_calc('AB-A', v_month);
  if (r->>'advance')::numeric <> 200000 or (r->>'net_total')::numeric <> 800000 or (r->>'remaining')::numeric <> 800000 then
    raise exception 'TES GAGAL 2: potongan bon tidak sesuai: %', r;
  end if;
  begin
    perform create_commission_payout(jsonb_build_object('barber_id', 'AB-A', 'period_month', v_month, 'base_salary', 1000000));
    raise exception 'TES GAGAL 2: pembayaran melebihi gaji bersih seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform create_commission_payout(jsonb_build_object('barber_id', 'AB-A', 'period_month', v_month, 'base_salary', 800000));
  if (payroll_calc('AB-A', v_month)->>'remaining')::numeric <> 0 then raise exception 'TES GAGAL 2: sisa gaji seharusnya 0'; end if;

  -- 3. bon dipindah ke bulan depan & ditandai lunas tunai
  v_id2 := save_employee_advance(jsonb_build_object('barber_id', 'AB-A', 'amount', 100000, 'deduct_month', v_next))->>'id';
  if (payroll_calc('AB-A', v_next)->>'advance')::numeric <> 100000 then raise exception 'TES GAGAL 3: bon bulan depan tidak terhitung'; end if;
  perform set_employee_advance_repaid(v_id2, true);
  if (payroll_calc('AB-A', v_next)->>'advance')::numeric <> 0 then raise exception 'TES GAGAL 3: bon lunas tunai masih memotong gaji'; end if;
  begin
    perform save_employee_advance(jsonb_build_object('barber_id', 'AB-A', 'amount', 1000, 'advance_date', today_wib()::date, 'deduct_month', '2020-01'));
    raise exception 'TES GAGAL 3: bulan potong sebelum tanggal bon seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 4. bon melebihi gaji
  perform save_employee_advance(jsonb_build_object('barber_id', 'AB-B', 'amount', 700000));
  r := payroll_calc('AB-B', v_month);
  if (r->>'net_total')::numeric <> 0 or (r->>'advance_excess')::numeric <> 200000 then raise exception 'TES GAGAL 4: kelebihan bon salah: %', r; end if;

  -- 5. manajer hanya cabangnya; barber hanya melihat bon sendiri
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  begin
    perform save_employee_advance(jsonb_build_object('barber_id', 'AB-B', 'amount', 10000));
    raise exception 'TES GAGAL 5: manajer bisa mencatat bon cabang lain';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform save_employee_advance(jsonb_build_object('id', v_id, 'barber_id', 'AB-A', 'amount', 250000));
  if (payroll_calc('AB-A', v_month)->>'advance')::numeric <> 250000 then raise exception 'TES GAGAL 5: ubah bon oleh manajer gagal'; end if;
  if exists (select 1 from jsonb_array_elements(list_employee_advances()) x where x->>'barber_id' = 'AB-B') then
    raise exception 'TES GAGAL 5: manajer melihat bon cabang lain';
  end if;
  begin
    perform delete_employee_advance(v_id);
    raise exception 'TES GAGAL 5: manajer bisa menghapus bon';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  r := list_employee_advances();
  if jsonb_array_length(r) <> 2 or exists (select 1 from jsonb_array_elements(r) x where x->>'barber_id' <> 'AB-A') then
    raise exception 'TES GAGAL 5: barber seharusnya hanya melihat 2 bon miliknya: %', r;
  end if;

  -- 6. owner menghapus bon
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform delete_employee_advance(v_id);
  if exists (select 1 from employee_advances where id = v_id) then raise exception 'TES GAGAL 6: bon tidak terhapus'; end if;
  raise notice 'Tes bon karyawan: SEMUA LULUS';
end $test$;
