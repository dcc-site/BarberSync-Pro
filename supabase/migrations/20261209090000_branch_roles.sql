-- =========================================================================
-- Peran per cabang: staf yang bertugas di beberapa cabang dapat memiliki peran
-- berbeda di tiap cabang, mis. Barber di cabang A dan Manager di cabang B.
--
-- - staff_branch_roles(barber_id, branch_id, role): peran khusus di cabang itu
--   (barber / admin / manager). Tanpa baris = ikut peran utama akun (profiles.role).
-- - Peran yang berlaku mengikuti CABANG TUGAS HARI INI (my_work_branch: shift yang
--   sedang dibuka -> jadwal hari ini -> cabang utama). Owner tidak terpengaruh.
-- - my_role(): peran efektif. app_assert() dan has_module() memakai peran ini,
--   sehingga semua RPC otomatis mengikuti peran per cabang.
-- - my_branch(): cakupan cabang. Bila peran khusus sedang berlaku -> cabang tugas
--   itu; selain itu cabang utama (sama seperti sebelumnya). my_home_branch() selalu
--   cabang utama.
-- - Hak akses khusus per pengguna (user_permissions) hanya berlaku untuk peran
--   utama; saat peran per cabang berbeda, modul mengikuti pengaturan peran tersebut.
-- =========================================================================

create table if not exists staff_branch_roles (
  barber_id  text not null references barbers(id) on delete cascade,
  branch_id  text not null references branches(id) on delete cascade,
  role       text not null check (role in ('barber', 'admin', 'manager')),
  updated_at text not null default now_wib(),
  primary key (barber_id, branch_id)
);
alter table staff_branch_roles enable row level security;
revoke all on staff_branch_roles from anon, authenticated;
grant select, insert, update, delete on staff_branch_roles to service_role;

-- Cabang utama (isi lama my_branch)
create or replace function my_home_branch() returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select case when (select role from profiles where id = auth.uid()) = 'owner' then null
              else (select b.branch_id from barbers b where b.user_id = auth.uid() limit 1) end
$$;
revoke all on function my_home_branch() from public, anon;
grant execute on function my_home_branch() to authenticated;

-- Cabang tugas hari ini: fallback ke cabang utama (bukan my_branch, agar tidak berputar)
create or replace function my_work_branch() returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select case when (select role from profiles where id = auth.uid()) = 'owner' then null else coalesce(
    (select sh.branch_id from barber_shifts sh join barbers b on b.id = sh.barber_id
      where b.user_id = auth.uid() and sh.closed_at is null and sh.branch_id is not null
      order by sh.opened_at desc limit 1),
    (select s.branch_id from barber_schedules s join barbers b on b.id = s.barber_id
      where b.user_id = auth.uid() and s.is_working
        and s.weekday = extract(dow from (now() at time zone 'Asia/Jakarta'))::int
        and s.branch_id is not null and exists (select 1 from branches br where br.id = s.branch_id and br.is_active)
      limit 1),
    my_home_branch()) end
$$;
revoke all on function my_work_branch() from public, anon;
grant execute on function my_work_branch() to authenticated;

-- Peran khusus di cabang tugas hari ini (null = tidak ada / ikut peran utama)
create or replace function my_branch_role() returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select r.role from staff_branch_roles r join barbers b on b.id = r.barber_id
   where b.user_id = auth.uid() and r.branch_id = my_work_branch()
     and (select role from profiles where id = auth.uid()) <> 'owner'
   limit 1
$$;
revoke all on function my_branch_role() from public, anon;
grant execute on function my_branch_role() to authenticated;

-- Peran efektif pengguna login
create or replace function my_role() returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select case when p.role = 'owner' then 'owner' else coalesce(my_branch_role(), p.role) end
    from profiles p where p.id = auth.uid()
$$;
revoke all on function my_role() from public, anon;
grant execute on function my_role() to authenticated;

-- Cakupan cabang: cabang tugas bila peran khusus berlaku, selain itu cabang utama
create or replace function my_branch() returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select case when (select role from profiles where id = auth.uid()) = 'owner' then null
              when my_branch_role() is not null then my_work_branch()
              else my_home_branch() end
$$;
revoke all on function my_branch() from public, anon;
grant execute on function my_branch() to authenticated;

-- Pemeriksaan akses memakai peran efektif
create or replace function app_assert(allowed text[]) returns text
language plpgsql security definer set search_path = public as $$
declare p profiles%rowtype; v_role text;
begin
  if auth.uid() is null then
    raise exception 'Sesi berakhir, silakan masuk lagi';
  end if;
  select * into p from profiles where id = auth.uid();
  if not found then
    raise exception 'Sesi tidak valid, silakan masuk lagi';
  end if;
  if lower(p.status) <> 'active' then
    raise exception 'Akun Anda sedang dinonaktifkan. Hubungi Admin.';
  end if;
  v_role := case when p.role = 'owner' then 'owner' else coalesce(my_branch_role(), p.role) end;
  if allowed is not null and not (v_role = any(allowed)) then
    raise exception 'Akses ditolak: Anda tidak memiliki izin untuk aksi ini.';
  end if;
  return v_role;
end $$;

-- Modul: peran efektif. Hak akses khusus per pengguna hanya untuk peran utama.
create or replace function has_module(p_module text) returns boolean
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_base text; v_role text; v_mods text; v_found boolean := false;
begin
  select role into v_base from profiles where id = auth.uid() and lower(status) = 'active';
  if v_base is null then return false; end if;
  if v_base = 'owner' then return true; end if;
  v_role := coalesce(my_branch_role(), v_base);

  if v_role = v_base then
    select allowed_modules into v_mods from user_permissions where user_id = auth.uid();
    v_found := found;
  end if;
  if not v_found then
    select allowed_modules into v_mods from permissions where role = v_role;
    if not found then
      v_mods := case v_role
        when 'manager' then 'dashboard,pos,booking,queue,customers,commissions,reports,schedule,booking_slots'
        when 'admin'   then 'dashboard,pos,booking,queue'
        when 'barber'  then 'dashboard,pos,booking,queue,commissions,schedule,booking_slots'
        else '' end;
    end if;
  end if;
  return v_mods = 'all' or p_module = any(string_to_array(v_mods, ','));
end $$;
revoke all on function has_module(text) from public, anon, authenticated;

-- Bon: manager (efektif) di cabangnya
create or replace function advance_can_manage(p_barber text) returns boolean
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v_role text; v_branch text;
begin
  if not exists (select 1 from profiles where id = auth.uid() and lower(status) = 'active') then return false; end if;
  v_role := my_role();
  if v_role = 'owner' then return true; end if;
  if v_role <> 'manager' or not has_module('advances') then return false; end if;
  v_branch := my_branch();
  return v_branch is null or p_barber is null
      or (select branch_id from barbers where id = p_barber) is not distinct from v_branch;
end $$;

-- Simpan peran per cabang (hanya Owner)
create or replace function save_staff_branch_roles(p_barber text, p_roles jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_name text; v_user uuid; r jsonb; v_br text; v_role text; v_n int := 0;
begin
  perform app_assert(array['owner']);
  select name, user_id into v_name, v_user from barbers where id = p_barber;
  if v_name is null then raise exception 'Data staf tidak ditemukan.'; end if;
  if v_user is not null and exists (select 1 from profiles where id = v_user and role = 'owner') then
    raise exception 'Peran Owner tidak dapat diatur per cabang.';
  end if;
  if jsonb_typeof(coalesce(p_roles, '[]'::jsonb)) <> 'array' then raise exception 'Format peran per cabang tidak valid.'; end if;

  delete from staff_branch_roles where barber_id = p_barber;
  for r in select value from jsonb_array_elements(coalesce(p_roles, '[]'::jsonb)) loop
    v_br := nullif(r->>'branch_id', '');
    v_role := nullif(r->>'role', '');
    if v_br is null or v_role is null then continue; end if;
    if v_role not in ('barber', 'admin', 'manager') then raise exception 'Peran tidak valid: %.', v_role; end if;
    if not exists (select 1 from branches where id = v_br) then raise exception 'Cabang tidak ditemukan.'; end if;
    insert into staff_branch_roles(barber_id, branch_id, role) values (p_barber, v_br, v_role)
      on conflict (barber_id, branch_id) do update set role = excluded.role, updated_at = now_wib();
    v_n := v_n + 1;
  end loop;
  perform log_activity('SAVE_BRANCH_ROLES', 'Mengatur peran per cabang ' || v_name || ' (' || v_n || ' cabang)');
  return jsonb_build_object('success', true, 'message', 'Peran per cabang ' || v_name || ' disimpan.');
end $$;
revoke all on function save_staff_branch_roles(text, jsonb) from public, anon;
grant execute on function save_staff_branch_roles(text, jsonb) to authenticated;

-- Profil & data aplikasi: kirim peran efektif, peran utama, dan daftar peran per cabang
do $do$
declare d text;
begin
  d := pg_get_functiondef('public.get_my_profile()'::regprocedure);
  if position('baseRole' in d) = 0 then
    if position($a$'role', p.role, 'status', p.status, 'branchId', my_work_branch(), 'homeBranchId', my_branch(),$a$ in d) = 0 then
      raise exception 'Anchor get_my_profile';
    end if;
    d := replace(d, $a$'role', p.role, 'status', p.status, 'branchId', my_work_branch(), 'homeBranchId', my_branch(),$a$,
      $a$'role', my_role(), 'baseRole', p.role, 'status', p.status, 'branchId', my_work_branch(), 'homeBranchId', my_branch(),
    'mainBranchId', my_home_branch(),$a$);
    execute d;
  end if;

  d := pg_get_functiondef('public.get_all_app_data()'::regprocedure);
  if position('staffBranchRoles' in d) = 0 then
    if position($a$    'myBranchId', v_branch,
    'homeBranchId', v_home,$a$ in d) = 0 then
      raise exception 'Anchor get_all_app_data';
    end if;
    d := replace(d, $a$    'myBranchId', v_branch,
    'homeBranchId', v_home,$a$, $a$    'myBranchId', v_branch,
    'homeBranchId', v_home,
    'mainBranchId', my_home_branch(),
    'myRole', v_role,
    'staffBranchRoles', (select coalesce(jsonb_agg(to_jsonb(sr) order by sr.barber_id, sr.branch_id), '[]'::jsonb)
        from staff_branch_roles sr
       where v_priv or sr.barber_id = (select id from barbers where user_id = v_uid limit 1)),$a$);
    execute d;
  end if;

  d := pg_get_functiondef('public.get_live_updates()'::regprocedure);
  if position('myRole' in d) = 0 then
    if position($a$    'myBranchId', v_branch,
    'sinceDate', v_from,$a$ in d) = 0 then
      raise exception 'Anchor get_live_updates';
    end if;
    d := replace(d, $a$    'myBranchId', v_branch,
    'sinceDate', v_from,$a$, $a$    'myBranchId', v_branch,
    'myRole', v_role,
    'homeBranchId', my_branch(),
    'sinceDate', v_from,$a$);
    execute d;
  end if;
end $do$;
