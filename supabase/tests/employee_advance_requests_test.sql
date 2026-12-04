-- Tes pengajuan bon oleh karyawan.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_a uuid := gen_random_uuid(); u_m uuid := gen_random_uuid(); u_x uuid := gen_random_uuid();
  v_month text := to_char(today_wib()::date, 'YYYY-MM');
  v_next text := to_char(today_wib()::date + interval '1 month', 'YYYY-MM');
  r jsonb; v_id text; v_id2 text; v_id3 text;
begin
  insert into branches(id, name, address, phone, is_active) values ('BRC-R2', 'Cabang Dua', 'Jl. Dua', '0', true);
  insert into auth.users(id, email) values (u_o, 'ro@t'), (u_a, 'ra@t'), (u_m, 'rm@t'), (u_x, 'rx@t');
  insert into profiles(id, name, email, role, status) values
    (u_o, 'Owner', 'ro@t', 'owner', 'active'), (u_a, 'Andi', 'ra@t', 'barber', 'active'),
    (u_m, 'Mira', 'rm@t', 'manager', 'active'), (u_x, 'Kasir', 'rx@t', 'admin', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id, base_salary) values
    ('RB-A', u_a, 'Andi', 'percent', 40, 'available', 'barber', 'BRC-001', 1000000),
    ('RB-M', u_m, 'Mira', 'percent', 0, 'available', 'barber', 'BRC-001', 2000000);
  insert into user_permissions(user_id, allowed_modules) values (u_m, 'dashboard,commissions,advances');

  -- 1. karyawan mengajukan bon; validasi
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  begin
    perform request_employee_advance(jsonb_build_object('amount', 100000));
    raise exception 'TES GAGAL 1: pengajuan tanpa alasan seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  begin
    perform request_employee_advance(jsonb_build_object('amount', 100000, 'notes', 'x', 'deduct_month', '2020-01'));
    raise exception 'TES GAGAL 1: bulan lampau seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  v_id := request_employee_advance(jsonb_build_object('amount', 300000, 'notes', 'Bayar sekolah anak'))->>'id';
  v_id2 := request_employee_advance(jsonb_build_object('amount', 50000, 'notes', 'Bensin', 'deduct_month', v_next))->>'id';
  if (select status from employee_advances where id = v_id) <> 'pending' then raise exception 'TES GAGAL 1: status awal harus pending'; end if;
  if (payroll_calc('RB-A', v_month)->>'advance')::numeric <> 0 then raise exception 'TES GAGAL 1: bon pending tidak boleh memotong gaji'; end if;
  if jsonb_array_length(list_employee_advances()) <> 2 then raise exception 'TES GAGAL 1: karyawan seharusnya melihat 2 pengajuan'; end if;
  -- kasir tanpa data karyawan tidak bisa mengajukan
  perform set_config('request.jwt.claims', json_build_object('sub', u_x)::text, true);
  begin
    perform request_employee_advance(jsonb_build_object('amount', 1000, 'notes', 'x'));
    raise exception 'TES GAGAL 1: akun tanpa data karyawan bisa mengajukan';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 2. barber tidak bisa menyetujui; pengajuan pending tidak bisa ditandai lunas / diubah
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  begin
    perform review_employee_advance(jsonb_build_object('id', v_id, 'approve', true));
    raise exception 'TES GAGAL 2: barber bisa menyetujui bon';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  begin
    perform set_employee_advance_repaid(v_id, true);
    raise exception 'TES GAGAL 2: pengajuan pending bisa ditandai lunas';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  begin
    perform save_employee_advance(jsonb_build_object('id', v_id, 'barber_id', 'RB-A', 'amount', 1000));
    raise exception 'TES GAGAL 2: pengajuan pending bisa diubah lewat form bon';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 3. manajer menyetujui dengan nominal disesuaikan -> memotong gaji
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  perform review_employee_advance(jsonb_build_object('id', v_id, 'approve', true, 'amount', 250000));
  r := payroll_calc('RB-A', v_month);
  if (r->>'advance')::numeric <> 250000 then raise exception 'TES GAGAL 3: bon disetujui tidak memotong gaji: %', r; end if;
  if (select requested_amount from employee_advances where id = v_id) <> 300000 then raise exception 'TES GAGAL 3: nominal pengajuan awal hilang'; end if;
  begin
    perform review_employee_advance(jsonb_build_object('id', v_id, 'approve', false, 'note', 'x'));
    raise exception 'TES GAGAL 3: pengajuan yang sudah diproses bisa diproses ulang';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  -- menolak wajib alasan
  begin
    perform review_employee_advance(jsonb_build_object('id', v_id2, 'approve', false));
    raise exception 'TES GAGAL 3: penolakan tanpa alasan seharusnya ditolak';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform review_employee_advance(jsonb_build_object('id', v_id2, 'approve', false, 'note', 'Bon bulan ini sudah cukup'));
  if (select status from employee_advances where id = v_id2) <> 'rejected' then raise exception 'TES GAGAL 3: status tolak salah'; end if;
  if (payroll_calc('RB-A', v_next)->>'advance')::numeric <> 0 then raise exception 'TES GAGAL 3: bon ditolak memotong gaji'; end if;

  -- 4. manajer tidak boleh menyetujui pengajuannya sendiri; owner boleh
  v_id3 := request_employee_advance(jsonb_build_object('amount', 100000, 'notes', 'Keperluan pribadi'))->>'id';
  begin
    perform review_employee_advance(jsonb_build_object('id', v_id3, 'approve', true));
    raise exception 'TES GAGAL 4: manajer menyetujui bon sendiri';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform review_employee_advance(jsonb_build_object('id', v_id3, 'approve', true));
  if (select status from employee_advances where id = v_id3) <> 'active' then raise exception 'TES GAGAL 4: owner gagal menyetujui'; end if;

  -- 5. karyawan membatalkan pengajuan miliknya yang masih menunggu
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  v_id2 := request_employee_advance(jsonb_build_object('amount', 20000, 'notes', 'Makan'))->>'id';
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  begin
    perform cancel_employee_advance_request(v_id2);
    raise exception 'TES GAGAL 5: orang lain bisa membatalkan pengajuan';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a)::text, true);
  perform cancel_employee_advance_request(v_id2);
  if (select status from employee_advances where id = v_id2) <> 'cancelled' then raise exception 'TES GAGAL 5: pembatalan gagal'; end if;
  begin
    perform cancel_employee_advance_request(v_id);
    raise exception 'TES GAGAL 5: bon yang sudah disetujui bisa dibatalkan karyawan';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  raise notice 'Tes pengajuan bon: SEMUA LULUS';
end $test$;
