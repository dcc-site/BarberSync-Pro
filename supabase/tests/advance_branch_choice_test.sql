-- Tes pilihan cabang saat mencatat bon karyawan.
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_m uuid := gen_random_uuid();
  v_today text := today_wib(); r jsonb; v_id text;
begin
  insert into branches(id, name, address, phone, is_active) values
    ('AB-X', 'Cabang X', '', '', true), ('AB-Y', 'Cabang Y', '', '', true), ('AB-Z', 'Cabang Z', '', '', false);
  insert into auth.users(id, email) values (u_o, 'abo@t'), (u_m, 'abm@t');
  insert into profiles(id, name, email, role, status) values
    (u_o, 'Owner', 'abo@t', 'owner', 'active'), (u_m, 'Mgr', 'abm@t', 'manager', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id) values
    ('AB-B', null, 'Bayu', 'percent', 40, 'available', 'barber', 'AB-X'),
    ('AB-M', u_m, 'Mgr', 'percent', 40, 'available', 'manager', 'AB-X');
  insert into user_permissions(user_id, allowed_modules) values (u_m, 'advances') on conflict (user_id) do update set allowed_modules = 'advances';

  -- 1. Owner memilih cabang Y untuk staf berpangkalan di X
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  r := save_employee_advance(jsonb_build_object('barber_id', 'AB-B', 'amount', 50000, 'advance_date', v_today, 'branch_id', 'AB-Y'));
  v_id := r->>'id';
  if (select branch_id from employee_advances where id = v_id) <> 'AB-Y' then raise exception 'TES GAGAL 1'; end if;

  -- 2. tanpa pilihan: cabang utama staf
  r := save_employee_advance(jsonb_build_object('barber_id', 'AB-B', 'amount', 10000, 'advance_date', v_today));
  if (select branch_id from employee_advances where id = r->>'id') <> 'AB-X' then raise exception 'TES GAGAL 2'; end if;

  -- 3. ubah cabang bon
  perform save_employee_advance(jsonb_build_object('id', v_id, 'barber_id', 'AB-B', 'amount', 50000, 'advance_date', v_today, 'branch_id', 'AB-X'));
  if (select branch_id from employee_advances where id = v_id) <> 'AB-X' then raise exception 'TES GAGAL 3'; end if;
  -- ubah tanpa pilihan: cabang tetap
  perform save_employee_advance(jsonb_build_object('id', v_id, 'barber_id', 'AB-B', 'amount', 60000, 'advance_date', v_today));
  if (select branch_id from employee_advances where id = v_id) <> 'AB-X' then raise exception 'TES GAGAL 3b'; end if;

  -- 4. cabang nonaktif ditolak
  begin
    perform save_employee_advance(jsonb_build_object('barber_id', 'AB-B', 'amount', 1000, 'advance_date', v_today, 'branch_id', 'AB-Z'));
    raise exception 'TES GAGAL 4';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;

  -- 5. manager tidak boleh memilih cabang lain
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  begin
    perform save_employee_advance(jsonb_build_object('barber_id', 'AB-B', 'amount', 1000, 'advance_date', v_today, 'branch_id', 'AB-Y'));
    raise exception 'TES GAGAL 5';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  r := save_employee_advance(jsonb_build_object('barber_id', 'AB-B', 'amount', 1000, 'advance_date', v_today, 'branch_id', 'AB-X'));
  if (select branch_id from employee_advances where id = r->>'id') <> 'AB-X' then raise exception 'TES GAGAL 5b'; end if;
  raise notice 'Tes cabang bon: SEMUA LULUS';
end $test$;
