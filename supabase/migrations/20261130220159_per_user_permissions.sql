-- Hak akses per pengguna (menimpa hak akses role). Tidak ada baris = ikut hak akses role.
create table if not exists user_permissions (
  user_id uuid primary key references profiles(id) on delete cascade,
  allowed_modules text not null default '',
  updated_at text not null default now_wib()
);
alter table user_permissions enable row level security;
revoke all on user_permissions from anon, authenticated;
grant select, insert, update, delete on user_permissions to service_role;

-- Modul baru: booking_slots (kuota slot booking per tanggal). Default untuk manager & barber.
update permissions set allowed_modules = allowed_modules || ',booking_slots'
 where role in ('manager', 'barber') and allowed_modules <> 'all' and allowed_modules not like '%booking_slots%';

-- Apakah pengguna login boleh memakai modul tertentu? (owner selalu boleh)
create or replace function has_module(p_module text) returns boolean
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_role text; v_mods text;
begin
  select role into v_role from profiles where id = auth.uid() and lower(status) = 'active';
  if v_role is null then return false; end if;
  if v_role = 'owner' then return true; end if;

  select allowed_modules into v_mods from user_permissions where user_id = auth.uid();
  if not found then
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

create or replace function require_module(p_module text) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not has_module(p_module) then
    raise exception 'Akses ditolak: hak akses modul "%" tidak diberikan untuk akun Anda.', p_module;
  end if;
end $$;

create or replace function require_any_module(p_modules text[]) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare m text;
begin
  foreach m in array p_modules loop
    if has_module(m) then return; end if;
  end loop;
  raise exception 'Akses ditolak: hak akses modul tidak diberikan untuk akun Anda.';
end $$;

revoke all on function has_module(text), require_module(text), require_any_module(text[]) from public, anon, authenticated;

-- Simpan / reset hak akses per pengguna (hanya Owner)
create or replace function save_user_permissions(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_uid uuid; v_target profiles%rowtype; m text; v_clean text[] := '{}';
begin
  perform app_assert(array['owner']);
  begin
    v_uid := (payload->>'user_id')::uuid;
  exception when others then
    raise exception 'Pengguna tidak valid.';
  end;
  select * into v_target from profiles where id = v_uid;
  if not found then raise exception 'Pengguna tidak ditemukan.'; end if;
  if v_target.role = 'owner' then raise exception 'Hak akses Owner tidak dapat diubah.'; end if;
  if jsonb_typeof(payload->'modules') is distinct from 'array' then
    raise exception 'Data modul tidak valid.';
  end if;
  for m in select jsonb_array_elements_text(payload->'modules') loop
    if m !~ '^[a-z_]{2,30}$' then raise exception 'Nama modul tidak valid.'; end if;
    if not (m = any(v_clean)) then v_clean := v_clean || m; end if;
  end loop;

  insert into user_permissions(user_id, allowed_modules, updated_at)
  values (v_uid, array_to_string(v_clean, ','), now_wib())
  on conflict (user_id) do update set allowed_modules = excluded.allowed_modules, updated_at = excluded.updated_at;

  perform log_activity('UPDATE_USER_PERMISSIONS', 'Mengatur hak akses khusus untuk ' || v_target.name);
  return jsonb_build_object('success', true, 'message', 'Hak akses khusus ' || v_target.name || ' berhasil disimpan.');
end $$;

create or replace function reset_user_permissions(p_user_id uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_name text;
begin
  perform app_assert(array['owner']);
  select name into v_name from profiles where id = p_user_id;
  delete from user_permissions where user_id = p_user_id;
  perform log_activity('RESET_USER_PERMISSIONS', 'Mengembalikan hak akses ' || coalesce(v_name, '') || ' ke pengaturan role');
  return jsonb_build_object('success', true, 'message', 'Hak akses ' || coalesce(v_name, 'pengguna') || ' dikembalikan mengikuti pengaturan role.');
end $$;

revoke all on function save_user_permissions(jsonb), reset_user_permissions(uuid) from public, anon;
grant execute on function save_user_permissions(jsonb), reset_user_permissions(uuid) to authenticated;

-- Kirim hak akses per pengguna ke aplikasi (Owner: semua; lainnya: milik sendiri)
do $do$
declare d text;
begin
  select pg_get_functiondef('public.get_all_app_data()'::regprocedure) into d;
  if position('userPermissions' in d) = 0 then
    if position($a$'barberSlotDays', (select coalesce(jsonb_agg$a$ in d) = 0 then
      raise exception 'Anchor get_all_app_data tidak ditemukan';
    end if;
    d := replace(d, $a$'barberSlotDays', (select coalesce(jsonb_agg$a$,
      $b$'userPermissions', (select coalesce(jsonb_agg(to_jsonb(up)), '[]'::jsonb) from user_permissions up where v_role = 'owner' or up.user_id = v_uid),
    'barberSlotDays', (select coalesce(jsonb_agg$b$);
    execute d;
  end if;
end $do$;

-- Terapkan cek modul di sisi server pada aksi yang bersangkutan
do $do$
declare r record; d text;
begin
  for r in select * from (values
    ('public.save_barber_schedule(jsonb)'::regprocedure,    'perform require_module(''schedule'');'),
    ('public.save_barber_time_off(jsonb)'::regprocedure,     'perform require_module(''schedule'');'),
    ('public.delete_barber_time_off(text)'::regprocedure,    'perform require_module(''schedule'');'),
    ('public.save_barber_slot_day(jsonb)'::regprocedure,     'perform require_module(''booking_slots'');'),
    ('public.delete_barber_slot_day(text, text)'::regprocedure, 'perform require_module(''booking_slots'');'),
    ('public.create_transaction(jsonb)'::regprocedure,       'perform require_module(''pos'');'),
    ('public.save_appointment(jsonb)'::regprocedure,         'perform require_any_module(array[''booking'',''queue'']);'),
    ('public.update_appointment_status(text, text)'::regprocedure, 'perform require_any_module(array[''booking'',''queue'']);'),
    ('public.delete_appointment(text)'::regprocedure,        'perform require_any_module(array[''booking'',''queue'']);')
  ) as t(sig, stmt) loop
    select pg_get_functiondef(r.sig) into d;
    if position('require_module' in d) = 0 and position('require_any_module' in d) = 0 then
      d := regexp_replace(d, '(app_assert\(array.*?\);)', '\1' || chr(10) || '  ' || r.stmt);
      if position(r.stmt in d) = 0 then
        raise exception 'Gagal menambah cek modul pada %', r.sig;
      end if;
      execute d;
    end if;
  end loop;

  -- save_appointment: cek modul spesifik (antrean vs booking) setelah tipe diketahui
  select pg_get_functiondef('public.save_appointment(jsonb)'::regprocedure) into d;
  if position($a$require_module(case when v_type$a$ in d) = 0 then
    if position($a$v_type := coalesce(nullif(payload->>'type', ''), 'booking');$a$ in d) = 0 then
      raise exception 'Anchor save_appointment (type) tidak ditemukan';
    end if;
    d := replace(d, $a$v_type := coalesce(nullif(payload->>'type', ''), 'booking');$a$,
      $b$v_type := coalesce(nullif(payload->>'type', ''), 'booking');
  perform require_module(case when v_type = 'walk_in' then 'queue' else 'booking' end);$b$);
    execute d;
  end if;
end $do$;
