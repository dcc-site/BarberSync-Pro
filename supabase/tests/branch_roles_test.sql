-- Tes peran per cabang: Barber di cabang A, Manager di cabang B (mengikuti cabang tugas hari ini).
-- Dijalankan otomatis oleh supabase/verify/verify.sh di dalam transaksi yang dibatalkan.
do $test$
declare
  u_o uuid := gen_random_uuid(); u_b uuid := gen_random_uuid();
  v_dow int := extract(dow from (now() at time zone 'Asia/Jakarta'))::int;
  r jsonb; ok boolean;
begin
  insert into branches(id, name, address, phone, is_active) values
    ('BR-A', 'Cabang A', '', '', true), ('BR-B', 'Cabang B', '', '', true);
  insert into auth.users(id, email) values (u_o, 'bro@t'), (u_b, 'brb@t');
  insert into profiles(id, name, email, role, status) values
    (u_o, 'Owner', 'bro@t', 'owner', 'active'), (u_b, 'Rafi', 'brb@t', 'barber', 'active');
  insert into barbers(id, user_id, name, commission_type, commission_value, status, staff_role, branch_id) values
    ('BR-R', u_b, 'Rafi', 'percent', 40, 'available', 'barber', 'BR-A');
  insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, branch_id)
    values ('BR-R', v_dow, true, '00:00', '23:59', 'BR-B');
  -- hak akses khusus pengguna (untuk peran utama Barber): hanya dashboard
  insert into user_permissions(user_id, allowed_modules) values (u_b, 'dashboard')
    on conflict (user_id) do update set allowed_modules = 'dashboard';

  -- 1. hanya Owner yang dapat mengatur
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  begin
    perform save_staff_branch_roles('BR-R', '[{"branch_id":"BR-B","role":"manager"}]');
    raise exception 'TES GAGAL 1: barber dapat mengatur peran';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  begin
    perform save_staff_branch_roles('BR-R', '[{"branch_id":"BR-B","role":"owner"}]');
    raise exception 'TES GAGAL 1: peran owner diterima';
  exception when others then if sqlerrm like 'TES GAGAL%' then raise; end if;
  end;
  r := save_staff_branch_roles('BR-R', '[{"branch_id":"BR-B","role":"manager"},{"branch_id":"BR-A","role":""}]');
  if (select count(*) from staff_branch_roles where barber_id = 'BR-R') <> 1 then raise exception 'TES GAGAL 1: jumlah baris'; end if;
  if my_role() <> 'owner' or my_branch() is not null then raise exception 'TES GAGAL 1: owner terpengaruh'; end if;

  -- 2. bertugas di cabang B hari ini -> Manager, cakupan cabang B
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  if my_role() <> 'manager' then raise exception 'TES GAGAL 2: peran %', my_role(); end if;
  if my_branch() <> 'BR-B' or my_home_branch() <> 'BR-A' then raise exception 'TES GAGAL 2: cabang % / %', my_branch(), my_home_branch(); end if;
  if app_assert(array['owner','manager']) <> 'manager' then raise exception 'TES GAGAL 2: app_assert'; end if;
  if not has_module('pos') then raise exception 'TES GAGAL 2: modul manager tidak berlaku'; end if;
  r := get_my_profile();
  if r->>'role' <> 'manager' or r->>'baseRole' <> 'barber' or r->>'mainBranchId' <> 'BR-A' or r->>'branchId' <> 'BR-B' then
    raise exception 'TES GAGAL 2: profil %', r;
  end if;
  r := get_all_app_data();
  if r->>'myRole' <> 'manager' or jsonb_array_length(r->'staffBranchRoles') <> 1 then raise exception 'TES GAGAL 2: data aplikasi'; end if;
  if (get_live_updates())->>'myRole' <> 'manager' then raise exception 'TES GAGAL 2: pembaruan langsung'; end if;

  -- 3. bertugas di cabang A -> kembali Barber (hak akses khusus pengguna berlaku lagi)
  update barber_schedules set branch_id = 'BR-A' where barber_id = 'BR-R' and weekday = v_dow;
  if my_role() <> 'barber' or my_branch() <> 'BR-A' then raise exception 'TES GAGAL 3: peran % cabang %', my_role(), my_branch(); end if;
  if has_module('pos') then raise exception 'TES GAGAL 3: hak akses khusus pengguna diabaikan'; end if;
  ok := false;
  begin
    perform app_assert(array['owner','manager']);
  exception when others then ok := true;
  end;
  if not ok then raise exception 'TES GAGAL 3: akses manager masih berlaku di cabang A'; end if;

  -- 4. shift yang sedang dibuka di cabang B -> Manager walau jadwal di A
  insert into barber_shifts(id, barber_id, branch_id, shift_date, opened_at)
    values ('BR-S1', 'BR-R', 'BR-B', (now() at time zone 'Asia/Jakarta')::date, now());
  if my_role() <> 'manager' then raise exception 'TES GAGAL 4: shift di cabang B'; end if;
  delete from barber_shifts where id = 'BR-S1';

  -- 5. peran dihapus -> ikut peran utama
  perform set_config('request.jwt.claims', json_build_object('sub', u_o)::text, true);
  perform save_staff_branch_roles('BR-R', '[]');
  update barber_schedules set branch_id = 'BR-B' where barber_id = 'BR-R' and weekday = v_dow;
  perform set_config('request.jwt.claims', json_build_object('sub', u_b)::text, true);
  if my_role() <> 'barber' or my_branch() <> 'BR-A' then raise exception 'TES GAGAL 5'; end if;
  raise notice 'Tes peran per cabang: SEMUA LULUS';
end $test$;
