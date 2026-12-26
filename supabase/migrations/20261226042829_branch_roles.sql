-- Peran per cabang: satu staf bisa punya jabatan berbeda di tiap cabang,
-- mis. Barber di cabang A dan Manajer di cabang B. Diatur Owner.
-- * staff_branch_roles: jabatan khusus di satu cabang. Cabang tanpa baris = ikut jabatan utama (profiles.role).
-- * Yang berlaku mengikuti cabang tugas (my_work_branch: shift terbuka > jadwal hari ini > cabang utama).
-- * my_role() = jabatan yang berlaku; app_assert, has_module, dan batas diskon memakainya.
-- * Staf yang punya peran per cabang dibatasi ke cabang tugasnya (my_branch, branch_role_covers*), sehingga
--   Manajer di B tidak bisa mengubah transaksi, shift, pengeluaran, atau gaji cabang A.
-- * Staf tanpa peran per cabang dan Owner: tidak ada yang berubah.
create or replace function pg_temp.tambal(p_fn text, p_old text, p_new text) returns void
language plpgsql as $f$
declare d text := pg_get_functiondef(p_fn::regprocedure);
begin
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor % tidak ditemukan / tidak unik: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $f$;

create table staff_branch_roles (
  barber_id text not null,
  branch_id text not null,
  role text not null check (role in ('barber', 'admin', 'manager')),
  updated_at timestamptz not null default now(),
  tenant_id text not null default app_tenant_id() references tenants(id),
  primary key (barber_id, branch_id),
  foreign key (tenant_id, barber_id) references barbers(tenant_id, id) on delete cascade,
  foreign key (tenant_id, branch_id) references branches(tenant_id, id) on delete cascade
);
create index staff_branch_roles_branch_idx on staff_branch_roles (tenant_id, branch_id);
alter table staff_branch_roles enable row level security;
revoke all on staff_branch_roles from anon, authenticated;
grant select, insert, update, delete on staff_branch_roles to service_role, barbersync_app;
create policy tenant_isolation on staff_branch_roles to barbersync_app
  using (tenant_id = (select app_tenant_id())) with check (tenant_id = (select app_tenant_id()));

-- ---------- jabatan dan cabang yang berlaku ----------
-- cabang utama (isi lama my_branch)
create function my_home_branch() returns text
language sql stable security definer set search_path to 'public', 'pg_temp' as $f$
  select case when (select role from profiles where id = auth.uid()) = 'owner' then null
              else (select b.branch_id from barbers b where b.user_id = auth.uid() limit 1) end
$f$;

select pg_temp.tambal('public.my_work_branch()', $a$    my_branch(),$a$, $b$    my_home_branch(),$b$);

create function has_branch_roles() returns boolean
language sql stable security definer set search_path to 'public', 'pg_temp' as $f$
  select coalesce((select role from profiles where id = auth.uid()) <> 'owner', false)
     and exists (select 1 from staff_branch_roles r join barbers b on b.id = r.barber_id where b.user_id = auth.uid())
$f$;

create function my_role() returns text
language sql stable security definer set search_path to 'public', 'pg_temp' as $f$
  select case when not has_branch_roles() then p.role else coalesce(
    (select r.role from staff_branch_roles r
       join barbers b on b.id = r.barber_id
       join branches br on br.id = r.branch_id and br.is_active
      where b.user_id = p.id and r.branch_id = my_work_branch() limit 1), p.role) end
    from profiles p where p.id = auth.uid()
$f$;

-- cakupan cabang untuk gaji, bon, dan shift
create or replace function my_branch() returns text
language sql stable security definer set search_path to 'public', 'pg_temp' as $f$
  select case when has_branch_roles() then my_work_branch() else my_home_branch() end
$f$;

-- true bila pengguna boleh menyentuh data cabang itu (hanya membatasi staf dengan peran per cabang)
create function branch_role_covers(p_branch text) returns boolean
language sql stable security definer set search_path to 'public', 'pg_temp' as $f$
  select not has_branch_roles() or coalesce(p_branch = my_work_branch(), false)
$f$;

-- sama, untuk data milik seorang staf: dirinya sendiri, atau staf yang cabang utamanya cabang tugas pengguna
create function branch_role_covers_staff(p_barber text) returns boolean
language sql stable security definer set search_path to 'public', 'pg_temp' as $f$
  select not has_branch_roles()
      or exists (select 1 from barbers where id = p_barber and (user_id = auth.uid() or branch_id = my_work_branch()))
$f$;

create function assert_branch_role_covers(p_ok boolean) returns void
language plpgsql set search_path to 'public', 'pg_temp' as $f$
begin
  if not coalesce(p_ok, false) then
    raise exception 'Akses ditolak: jabatan Anda hari ini hanya berlaku untuk cabang tempat Anda bertugas.';
  end if;
end $f$;

select pg_temp.tambal('public.app_assert_view(text[])', $a$declare p profiles%rowtype;$a$, $b$declare p profiles%rowtype; v_role text;$b$);
select pg_temp.tambal('public.app_assert_view(text[])', $a$  if allowed is not null and not (p.role = any(allowed)) then$a$,
$b$  v_role := my_role();
  if allowed is not null and not (v_role = any(allowed)) then$b$);
select pg_temp.tambal('public.app_assert_view(text[])', $a$  return p.role;$a$, $b$  return v_role;$b$);

-- hak akses khusus seseorang dibuat untuk jabatan utamanya, jadi tidak dipakai saat jabatan cabang berbeda
select pg_temp.tambal('public.has_module(text)', $a$declare v_role text; v_mods text;$a$, $b$declare v_base text; v_role text; v_mods text;$b$);
select pg_temp.tambal('public.has_module(text)', $a$  select role into v_role from profiles where id = auth.uid() and lower(status) = 'active';
  if v_role is null then return false; end if;$a$, $b$  select role into v_base from profiles where id = auth.uid() and lower(status) = 'active';
  if v_base is null then return false; end if;
  v_role := my_role();$b$);
select pg_temp.tambal('public.has_module(text)', $a$from user_permissions where user_id = auth.uid();$a$, $b$from user_permissions where user_id = auth.uid() and v_role = v_base;$b$);

select pg_temp.tambal('public.advance_can_manage(text)', $a$  select role into v_role from profiles where id = auth.uid() and lower(status) = 'active';$a$,
  $b$  select my_role() into v_role from profiles where id = auth.uid() and lower(status) = 'active';$b$);
select pg_temp.tambal('public.pos_check_payload(jsonb)', $a$v_role := (select role from profiles where id = auth.uid());$a$, $b$v_role := my_role();$b$);

-- ---------- batas cabang pada penyimpanan dan laporan ----------
select pg_temp.tambal('public.void_transaction(text,text)', $a$  if not found then raise exception 'Data transaksi tidak ditemukan.'; end if;$a$,
$b$  if not found then raise exception 'Data transaksi tidak ditemukan.'; end if;
  perform assert_branch_role_covers(branch_role_covers(t.branch_id));$b$);
select pg_temp.tambal('public.shift_update(jsonb)', $a$  perform shift_target(s.barber_id);$a$,
$b$  perform shift_target(s.barber_id);
  perform assert_branch_role_covers(branch_role_covers(s.branch_id));$b$);
select pg_temp.tambal('public.shift_report(text)', $a$  perform shift_target(s.barber_id);$a$,
$b$  perform shift_target(s.barber_id);
  perform assert_branch_role_covers(branch_role_covers(s.branch_id)
    or exists (select 1 from barbers where id = s.barber_id and user_id = auth.uid()));$b$);
select pg_temp.tambal('public.save_expense(jsonb)', $a$  if v_id is not null then$a$,
$b$  if v_id is not null then
    perform assert_branch_role_covers(branch_role_covers(e.branch_id)) from expenses e where e.id = v_id;$b$);
select pg_temp.tambal('public.save_barber(jsonb)', $a$    if not found then raise exception 'Data Staff tidak ditemukan.'; end if;
    if (select role$a$, $b$    if not found then raise exception 'Data Staff tidak ditemukan.'; end if;
    perform assert_branch_role_covers(branch_role_covers_staff(v_id));
    if (select role$b$);
select pg_temp.tambal('public.update_barber_status(text,text)', $a$  update barbers set status = p_status$a$,
$b$  perform assert_branch_role_covers(branch_role_covers_staff(p_id)
    or barber_branch_on(p_id, today_wib()::date) = my_branch());
  update barbers set status = p_status$b$);
select pg_temp.tambal('public.save_barber_slot(jsonb)', $a$  update barbers set booking_slot_minutes$a$,
$b$  perform assert_branch_role_covers(branch_role_covers_staff(v_barber));
  update barbers set booking_slot_minutes$b$);
select pg_temp.tambal('public.attendance_month(text,text)', $a$then (p_barber is null or x.id = p_barber) else$a$,
  $b$then (p_barber is null or x.id = p_barber) and branch_role_covers_staff(x.id) else$b$);
select pg_temp.tambal('public.shift_edit_history(text,text)', $a$  return (select coalesce($a$,
$b$  perform assert_branch_role_covers(branch_role_covers_staff(p_barber));
  return (select coalesce($b$);

-- ---------- pengaturan (Owner) ----------
create function save_staff_branch_roles(p_barber text, p_roles jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'pg_temp' as $f$
declare b barbers%rowtype; r jsonb; v_br text; v_role text; v_log text := '';
begin
  perform app_assert(array['owner']);
  select * into b from barbers where id = p_barber and archived_at is null for update;
  if not found then raise exception 'Data staf tidak ditemukan.'; end if;
  if jsonb_typeof(p_roles) is distinct from 'array' then raise exception 'Format peran per cabang tidak valid.'; end if;
  if jsonb_array_length(p_roles) > 0 then
    if b.user_id is null then raise exception 'Staf ini belum punya akun login.'; end if;
    if exists (select 1 from profiles where id = b.user_id and role = 'owner') then
      raise exception 'Peran Owner tidak dapat diatur per cabang.';
    end if;
    if b.branch_id is null then raise exception 'Isi Cabang Utama staf ini dulu sebelum mengatur peran per cabang.'; end if;
  end if;

  delete from staff_branch_roles where barber_id = p_barber;
  for r in select value from jsonb_array_elements(p_roles) loop
    v_br := r->>'branch_id'; v_role := r->>'role';
    if v_role is null or v_role not in ('barber', 'admin', 'manager') then raise exception 'Peran cabang tidak valid.'; end if;
    if not exists (select 1 from branches where id = v_br) then raise exception 'Cabang tidak ditemukan.'; end if;
    if exists (select 1 from staff_branch_roles where barber_id = p_barber and branch_id = v_br) then
      raise exception 'Satu cabang hanya boleh punya satu peran.';
    end if;
    insert into staff_branch_roles(barber_id, branch_id, role) values (p_barber, v_br, v_role);
    v_log := v_log || case when v_log = '' then '' else ', ' end || (select name from branches where id = v_br) || ' = ' ||
      case v_role when 'manager' then 'Manajer' when 'admin' then 'Kasir' else 'Barber' end;
  end loop;
  perform log_activity('SAVE_BRANCH_ROLES', 'Mengatur peran per cabang ' || b.name || ': ' || coalesce(nullif(v_log, ''), 'ikut jabatan utama'));
  return jsonb_build_object('success', true, 'message', 'Peran per cabang ' || b.name || ' disimpan.');
end $f$;

-- Peran per cabang melekat pada orangnya: hilang bila akun login baris staf diganti/dilepas (termasuk diarsipkan).
-- Berjalan dengan hak pemanggil, seperti profiles_role_changed.
create function barbers_branch_roles_guard() returns trigger
language plpgsql set search_path to 'public', 'pg_temp' as $f$
begin
  if new.user_id is distinct from old.user_id then
    delete from staff_branch_roles where barber_id = new.id;
  elsif new.branch_id is null and exists (select 1 from staff_branch_roles where barber_id = new.id) then
    raise exception '% punya peran per cabang, jadi Cabang Utama tidak boleh kosong. Hapus dulu peran per cabangnya.', new.name;
  end if;
  return null;
end $f$;
create trigger barbers_branch_roles_guard after update of user_id, branch_id on barbers for each row
  when (old.user_id is distinct from new.user_id or old.branch_id is distinct from new.branch_id)
  execute function barbers_branch_roles_guard();

-- Dipakai edge function admin-users sebelum membuat/mengubah akun: mengembalikan jabatan yang berlaku.
create function account_manager_role(p_target uuid default null) returns text
language plpgsql security definer set search_path to 'public', 'pg_temp' as $f$
declare v_role text := app_assert_view(array['owner', 'manager']);
begin
  if v_role = 'owner' then return v_role; end if;
  if not has_module('barbers') then raise exception 'Akses ditolak: izin Data Barber tidak diberikan untuk akun Anda.'; end if;
  if p_target is not null then
    if exists (select 1 from staff_branch_roles r join barbers b on b.id = r.barber_id where b.user_id = p_target and r.role = 'manager') then
      raise exception 'Akun staf yang menjadi Manajer di salah satu cabang hanya dapat diubah oleh Owner.';
    end if;
    perform assert_branch_role_covers(not has_branch_roles()
      or exists (select 1 from barbers where user_id = p_target and branch_role_covers_staff(id)));
  end if;
  return v_role;
end $f$;

-- ---------- data yang dikirim ke aplikasi ----------
select pg_temp.tambal('public.get_my_profile()', $a$'role', p.role, 'status', p.status, 'branchId', my_work_branch(), 'homeBranchId', my_branch(),$a$,
  $b$'role', my_role(), 'baseRole', p.role, 'status', p.status, 'branchId', my_work_branch(), 'homeBranchId', my_branch(),
    'mainBranchId', my_home_branch(),$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$    'homeBranchId', v_home,$a$, $b$    'homeBranchId', v_home,
    'mainBranchId', my_home_branch(),
    'myRole', v_role,
    'baseRole', (select role from profiles where id = v_uid),
    'branchRoleScoped', has_branch_roles(),
    'staffBranchRoles', (select coalesce(jsonb_agg(jsonb_build_object('barber_id', r.barber_id, 'branch_id', r.branch_id, 'role', r.role)
        order by r.barber_id, r.branch_id), '[]'::jsonb) from staff_branch_roles r where v_priv or r.barber_id = v_my_barber),$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$case when v_pay or b.user_id = v_uid then to_jsonb(b)$a$,
  $b$case when v_pay and branch_role_covers_staff(b.id) or b.user_id = v_uid then to_jsonb(b)$b$);
select pg_temp.tambal('public.get_live_updates()', $a$    'myBranchId', v_branch,$a$, $b$    'myBranchId', v_branch,
    'homeBranchId', my_branch(),
    'mainBranchId', my_home_branch(),
    'myRole', v_role,
    'baseRole', (select role from profiles where id = v_uid),$b$);

-- ---------- pemilik dan hak panggil ----------
do $do$
declare f text;
begin
  foreach f in array array['my_home_branch()', 'has_branch_roles()', 'my_role()', 'branch_role_covers(text)', 'branch_role_covers_staff(text)',
    'assert_branch_role_covers(boolean)', 'barbers_branch_roles_guard()', 'save_staff_branch_roles(text,jsonb)', 'account_manager_role(uuid)'] loop
    execute format('alter function %s owner to barbersync_app', f);
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $do$;
grant execute on function save_staff_branch_roles(text, jsonb), account_manager_role(uuid) to authenticated;
