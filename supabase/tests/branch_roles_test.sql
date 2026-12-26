-- Tes peran per cabang: Rafi = Barber di A (utama), Manajer di B, Kasir di C. Termasuk batas cabang dan antar toko.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_r uuid := gen_random_uuid(); u_a uuid := gen_random_uuid(); u_b uuid := gen_random_uuid();
  u_m uuid := gen_random_uuid(); u_x uuid := gen_random_uuid(); u_y uuid := gen_random_uuid();
  v_today date := today_wib()::date; v_dow int := extract(dow from today_wib()::date)::int;
  g jsonb; q text; v_t text;
begin
  insert into tenants(id, slug, name, plan) values ('BR-T1', 'br-t1', 'Toko 1', 'bisnis'), ('BR-T2', 'br-t2', 'Toko 2', 'bisnis');
  insert into auth.users(id, email) values (u_o, 'o@br'), (u_r, 'r@br'), (u_a, 'a@br'), (u_b, 'b@br'), (u_m, 'm@br'), (u_x, 'x@br'), (u_y, 'y@br');
  insert into branches(id, name, address, phone, is_active, tenant_id) values ('BR-A', 'A', '', '', true, 'BR-T1'), ('BR-B', 'B', '', '', true, 'BR-T1'),
    ('BR-C', 'C', '', '', true, 'BR-T1'), ('BR-X', 'X', '', '', true, 'BR-T2');
  insert into profiles(id, name, email, role, status, tenant_id) values (u_o, 'Owner', 'o@br', 'owner', 'active', 'BR-T1'), (u_r, 'Rafi', 'r@br', 'barber', 'active', 'BR-T1'),
    (u_a, 'Ani', 'a@br', 'barber', 'active', 'BR-T1'), (u_b, 'Budi', 'b@br', 'barber', 'active', 'BR-T1'), (u_m, 'Mira', 'm@br', 'manager', 'active', 'BR-T1'),
    (u_x, 'Owner X', 'x@br', 'owner', 'active', 'BR-T2'), (u_y, 'Yan', 'y@br', 'barber', 'active', 'BR-T2');
  insert into barbers(id, user_id, name, commission_type, commission_value, staff_role, branch_id, base_salary, tenant_id) values
    ('BR-R', u_r, 'Rafi', 'percent', 40, 'barber', 'BR-A', 1000000, 'BR-T1'), ('BR-SA', u_a, 'Ani', 'percent', 40, 'barber', 'BR-A', 1111111, 'BR-T1'),
    ('BR-SB', u_b, 'Budi', 'percent', 40, 'barber', 'BR-B', 2222222, 'BR-T1'), ('BR-SM', u_m, 'Mira', 'percent', 0, 'manager', 'BR-A', 1, 'BR-T1'),
    ('BR-SY', u_y, 'Yan', 'percent', 40, 'barber', 'BR-X', 1, 'BR-T2');
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, branch_id, tenant_id) values ('BR-R', v_dow, true, '00:00', '23:59', 'BR-B', 'BR-T1');
  insert into permissions(role, allowed_modules, tenant_id) values ('manager', 'all', 'BR-T1'), ('admin', 'dashboard,pos', 'BR-T1'), ('barber', 'dashboard,pos', 'BR-T1');
  insert into user_permissions(user_id, allowed_modules, tenant_id) values (u_r, 'dashboard', 'BR-T1');
  insert into expenses(id, category, amount, expense_date, description, recorded_by, branch_id, tenant_id) values
    ('BR-EA', 'x', 1, v_today, 'x', u_o, 'BR-A', 'BR-T1'), ('BR-EB', 'x', 1, v_today, 'x', u_o, 'BR-B', 'BR-T1');
  insert into transactions(id, invoice_no, cashier_id, subtotal, total, payment_method, status, created_at, branch_id, tenant_id) values
    ('BR-TA', 'INV-A', u_o, 1, 1, 'QRIS', 'paid', now_wib(), 'BR-A', 'BR-T1'), ('BR-TB', 'INV-B', u_o, 1, 1, 'QRIS', 'paid', now_wib(), 'BR-B', 'BR-T1'),
    ('BR-TX', 'INV-X', u_x, 1, 1, 'QRIS', 'paid', now_wib(), 'BR-X', 'BR-T2');
  insert into barber_shifts(id, barber_id, branch_id, shift_date, opened_at, closed_at, tenant_id) values
    ('BR-HA', 'BR-SB', 'BR-A', v_today - 1, now() - interval '30 hours', now() - interval '25 hours', 'BR-T1'),
    ('BR-HB', 'BR-SB', 'BR-B', v_today - 2, now() - interval '54 hours', now() - interval '49 hours', 'BR-T1');

  -- 1. tanpa peran per cabang tidak ada yang berubah: tetap Barber, cakupan cabang utama, manajer lama tidak dibatasi
  perform set_config('request.jwt.claims', json_build_object('sub', u_r)::text, true);
  if my_role() <> 'barber' or my_branch() <> 'BR-A' or my_work_branch() <> 'BR-B' or has_branch_roles() then raise exception 'TES GAGAL 1'; end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  if my_role() <> 'manager' or not branch_role_covers('BR-B') or not branch_role_covers_staff('BR-SB') then raise exception 'TES GAGAL 1b'; end if;

  -- 2. hanya Owner toko itu yang bisa mengatur, dengan data yang sah
  foreach q in array array[
    'R:Akses ditolak%:select save_staff_branch_roles(''BR-R'', ''[{"branch_id":"BR-B","role":"manager"}]'')',
    'M:Akses ditolak%:select save_staff_branch_roles(''BR-R'', ''[{"branch_id":"BR-B","role":"manager"}]'')',
    'X:Data staf tidak ditemukan.:select save_staff_branch_roles(''BR-R'', ''[{"branch_id":"BR-X","role":"manager"}]'')',
    'O:Data staf tidak ditemukan.:select save_staff_branch_roles(''BR-SY'', ''[{"branch_id":"BR-B","role":"manager"}]'')',
    'O:Cabang tidak ditemukan.:select save_staff_branch_roles(''BR-R'', ''[{"branch_id":"BR-X","role":"manager"}]'')',
    'O:Peran cabang tidak valid.:select save_staff_branch_roles(''BR-R'', ''[{"branch_id":"BR-B","role":"owner"}]'')',
    'O:Satu cabang hanya%:select save_staff_branch_roles(''BR-R'', ''[{"branch_id":"BR-B","role":"admin"},{"branch_id":"BR-B","role":"manager"}]'')'] loop
    perform set_config('request.jwt.claims', json_build_object('sub', case left(q, 1) when 'R' then u_r when 'M' then u_m when 'X' then u_x else u_o end)::text, true);
    begin execute 'select' || substr(q, position(':select' in q) + 7); raise exception 'TES GAGAL 2: lolos %', q;
    exception when others then if sqlerrm not like split_part(q, ':', 2) then raise exception 'TES GAGAL 2: % -> %', q, sqlerrm; end if; end;
  end loop;
  if exists (select 1 from staff_branch_roles) then raise exception 'TES GAGAL 2: ada baris tersimpan'; end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform save_staff_branch_roles('BR-R', '[{"branch_id":"BR-B","role":"manager"},{"branch_id":"BR-C","role":"admin"}]');
  if my_role() <> 'owner' or my_branch() is not null or jsonb_array_length(get_all_app_data()->'staffBranchRoles') <> 2 then raise exception 'TES GAGAL 2: owner'; end if;

  -- 3. bertugas di B: Manajer, memakai izin Manajer (bukan hak khusus Barber), cakupan B
  perform set_config('request.jwt.claims', json_build_object('sub', u_r)::text, true);
  if my_role() <> 'manager' or my_branch() <> 'BR-B' or app_assert(array['manager']) <> 'manager' or not has_module('expenses') then raise exception 'TES GAGAL 3'; end if;
  g := get_my_profile();
  if g->>'role' <> 'manager' or g->>'baseRole' <> 'barber' or g->>'mainBranchId' <> 'BR-A' or g->>'branchId' <> 'BR-B' then raise exception 'TES GAGAL 3: profil %', g; end if;
  g := get_all_app_data();
  if g->>'myRole' <> 'manager' or g->>'baseRole' <> 'barber' or not (g->>'branchRoleScoped')::boolean or get_live_updates()->>'myRole' <> 'manager' then raise exception 'TES GAGAL 3: data'; end if;
  if g->>'transactions' like '%BR-TA%' or g->>'transactions' not like '%BR-TB%' or g->>'expenses' like '%BR-EA%' or g->>'expenses' not like '%BR-EB%' then raise exception 'TES GAGAL 3: cakupan'; end if;
  if g->>'barbers' like '%1111111%' or g->>'barbers' not like '%2222222%' then raise exception 'TES GAGAL 3: gaji cabang A terlihat'; end if;
  if payroll_rows(left(today_wib(), 7))::text like '%BR-SA%' or attendance_month(left(today_wib(), 7))::text like '%BR-SA%' then raise exception 'TES GAGAL 3: gaji/absensi A'; end if;
  if g::text like '%BR-TX%' or g::text like '%BR-SY%' or g::text like '%BR-X%' then raise exception 'TES GAGAL 3: data toko lain'; end if;

  -- 4. Manajer di B tidak bisa mengubah data cabang A atau toko lain
  foreach q in array array['void_transaction(''BR-TA'')', 'void_transaction(''BR-TX'')', 'save_expense(''{"id":"BR-EA","category":"a","description":"b","amount":9}'')',
    'save_barber(''{"id":"BR-SA","name":"Ani","commission_value":90}'')', 'save_barber(''{"id":"BR-SY","name":"Yan","commission_value":90}'')',
    'update_barber_status(''BR-SA'', ''off'')', 'save_barber_slot(''{"barber_id":"BR-SA","slot_minutes":15}'')',
    'shift_update(''{"id":"BR-HA","open_time":"08:00","close_time":"09:00","note":"x"}'')', 'shift_report(''BR-HA'')',
    'shift_edit_history(left(today_wib(), 7), ''BR-SA'')', 'save_employee_advance(''{"barber_id":"BR-SA","amount":1000}'')',
    'save_staff_branch_roles(''BR-R'', ''[]'')', format('account_manager_role(%L)', u_a), format('account_manager_role(%L)', u_r), format('account_manager_role(%L)', u_y)] loop
    begin execute 'select ' || q; raise exception 'TES GAGAL 4: lolos %', q;
    exception when others then
      if sqlerrm !~ '^(Akses ditolak|Data transaksi tidak ditemukan|Data Staff tidak ditemukan|Akun staf yang menjadi Manajer)' then raise exception 'TES GAGAL 4: % -> %', q, sqlerrm; end if;
    end;
  end loop;
  -- di cabang B boleh
  perform void_transaction('BR-TB'); perform save_expense('{"id":"BR-EB","category":"a","description":"b","amount":9}');
  perform save_barber(jsonb_build_object('id', 'BR-SB', 'user_id', u_b, 'name', 'Budi', 'commission_value', 45));
  perform update_barber_status('BR-SB', 'busy'); perform shift_report('BR-HB');
  perform shift_update('{"id":"BR-HB","open_time":"08:00","close_time":"09:00","note":"x"}');
  if account_manager_role(u_b) <> 'manager' or account_manager_role() <> 'manager' then raise exception 'TES GAGAL 4: akun B'; end if;

  -- 5. bertugas di C: Kasir dengan batas diskon Kasir; di A: Barber dengan hak khususnya sendiri
  update barber_schedules set branch_id = 'BR-C' where barber_id = 'BR-R';
  if my_role() <> 'admin' or has_module('expenses') or not has_module('pos') then raise exception 'TES GAGAL 5: kasir'; end if;
  begin perform void_transaction('BR-TA'); raise exception 'TES GAGAL 5: kasir void';
  exception when others then if sqlerrm not like 'Akses ditolak%' then raise; end if; end;
  insert into services(id, name, price, duration_minutes, tenant_id) values ('BR-S', 'Cukur', 100000, 30, 'BR-T1');
  insert into shop_settings(key, value, tenant_id) values ('pos_discount_max_admin', '10', 'BR-T1');
  begin perform pos_check_payload('{"discount_total":50000,"items":[{"item_type":"service","item_id":"BR-S","barber_id":"BR-SB","qty":1,"unit_price":100000}]}');
    raise exception 'TES GAGAL 5: diskon';
  exception when others then if sqlerrm not like 'Diskon melebihi batas untuk Kasir%' then raise; end if; end;
  update barber_schedules set branch_id = 'BR-A' where barber_id = 'BR-R';
  if my_role() <> 'barber' or has_module('pos') or not has_module('dashboard') then raise exception 'TES GAGAL 5: barber'; end if;
  begin perform account_manager_role(); raise exception 'TES GAGAL 5: akun';
  exception when others then if sqlerrm not like 'Akses ditolak%' then raise; end if; end;

  -- 6. shift yang terbuka menang atas jadwal; cabang nonaktif memakai jabatan utama
  insert into barber_shifts(id, barber_id, branch_id, shift_date, opened_at, tenant_id) values ('BR-HO', 'BR-R', 'BR-B', v_today, now(), 'BR-T1');
  if my_role() <> 'manager' then raise exception 'TES GAGAL 6'; end if;
  update branches set is_active = false where id = 'BR-B';
  if my_role() <> 'barber' then raise exception 'TES GAGAL 6: cabang nonaktif'; end if;
  update branches set is_active = true where id = 'BR-B';
  delete from barber_shifts where id = 'BR-HO';

  -- 7. kebalikannya: Manajer utama yang menjadi Barber di B; akun Manajer cabang tidak bisa diambil alih manajer lain
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  begin perform account_manager_role(u_r); raise exception 'TES GAGAL 7: akun Rafi';
  exception when others then if sqlerrm not like 'Akun staf yang menjadi Manajer%' then raise; end if; end;
  if account_manager_role(u_a) <> 'manager' then raise exception 'TES GAGAL 7: manajer biasa'; end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform save_staff_branch_roles('BR-SM', '[{"branch_id":"BR-B","role":"barber"}]');
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, branch_id, tenant_id) values ('BR-SM', v_dow, true, '00:00', '23:59', 'BR-B', 'BR-T1');
  perform set_config('request.jwt.claims', json_build_object('sub', u_m)::text, true);
  if my_role() <> 'barber' or has_module('expenses') then raise exception 'TES GAGAL 7: masih manajer'; end if;

  -- 8. cabang utama tidak boleh dikosongkan; peran hilang bila akun dilepas; daftar kosong menghapus peran
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  begin update barbers set branch_id = null where id = 'BR-R'; raise exception 'TES GAGAL 8: cabang utama kosong';
  exception when others then if sqlerrm not like '%punya peran per cabang%' then raise; end if; end;
  perform save_staff_branch_roles('BR-SM', '[]');
  if exists (select 1 from staff_branch_roles where barber_id = 'BR-SM') then raise exception 'TES GAGAL 8: hapus'; end if;
  update barbers set user_id = null where id = 'BR-R';
  if exists (select 1 from staff_branch_roles) then raise exception 'TES GAGAL 8: akun dilepas'; end if;

  -- 9. antar toko: RLS menutup baris toko lain, foreign key menolak campuran toko
  insert into staff_branch_roles(barber_id, branch_id, role, tenant_id) values ('BR-SY', 'BR-X', 'manager', 'BR-T2');
  set local role barbersync_app;
  if exists (select 1 from staff_branch_roles) then raise exception 'TES GAGAL 9: baris toko lain terlihat'; end if;
  update staff_branch_roles set role = 'barber'; delete from staff_branch_roles;
  reset role;
  if (select role from staff_branch_roles where barber_id = 'BR-SY') is distinct from 'manager' then raise exception 'TES GAGAL 9: baris toko lain berubah'; end if;
  foreach v_t in array array['BR-T1', 'BR-T2'] loop
    begin insert into staff_branch_roles(barber_id, branch_id, role, tenant_id) values ('BR-SY', 'BR-B', 'manager', v_t); raise exception 'TES GAGAL 9: campuran toko';
    exception when foreign_key_violation then null; end;
  end loop;
  perform set_config('request.jwt.claims', json_build_object('sub', u_x)::text, true);
  if jsonb_array_length(get_all_app_data()->'staffBranchRoles') <> 1 then raise exception 'TES GAGAL 9: owner toko 2'; end if;

  -- 10. hak panggil
  if has_table_privilege('authenticated', 'staff_branch_roles', 'select') or has_table_privilege('anon', 'staff_branch_roles', 'select')
     or has_function_privilege('anon', 'save_staff_branch_roles(text,jsonb)', 'execute') or has_function_privilege('anon', 'account_manager_role(uuid)', 'execute')
     or has_function_privilege('authenticated', 'my_role()', 'execute') or not has_function_privilege('authenticated', 'save_staff_branch_roles(text,jsonb)', 'execute')
     then raise exception 'TES GAGAL 10'; end if;
  raise notice 'Tes peran per cabang: SEMUA LULUS';
end $test$;
