create table if not exists barber_schedules (
  barber_id text not null,
  weekday int not null check (weekday between 0 and 6),
  is_working boolean not null default true,
  start_time text not null default '09:00',
  end_time text not null default '21:00',
  primary key (barber_id, weekday)
);

create table if not exists barber_time_off (
  id text primary key,
  barber_id text not null,
  off_date date not null,
  start_time text not null default '',
  end_time text not null default '',
  reason text not null default '',
  created_at text not null default now_wib()
);
create index if not exists idx_time_off_barber_date on barber_time_off(barber_id, off_date);

alter table barber_schedules enable row level security;
alter table barber_time_off enable row level security;
revoke all on barber_schedules, barber_time_off from anon, authenticated;

create or replace function to_min(t text) returns int
language sql immutable set search_path = public, pg_temp as $$
  select case when t ~ '^[0-9]{1,2}:[0-9]{2}$'
              then split_part(t, ':', 1)::int * 60 + split_part(t, ':', 2)::int
              else null end
$$;

-- Apakah barber bisa menerima booking pada tanggal & jam tertentu (jadwal kerja + libur)
create or replace function barber_available(p_barber text, p_date date, p_time text) returns boolean
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  s barber_schedules%rowtype;
  v_dow int := extract(dow from p_date)::int;
  v_start text; v_end text; v_min int;
begin
  v_min := to_min(p_time);
  if v_min is null then return false; end if;

  select * into s from barber_schedules where barber_id = p_barber and weekday = v_dow;
  if found then
    if not s.is_working then return false; end if;
    v_start := s.start_time; v_end := s.end_time;
  else
    v_start := coalesce(nullif((select value from shop_settings where key = 'booking_open_time'), ''), '09:00');
    v_end := coalesce(nullif((select value from shop_settings where key = 'booking_close_time'), ''), '21:00');
  end if;

  if v_min < to_min(v_start) or v_min >= to_min(v_end) then return false; end if;

  if exists (select 1 from barber_time_off t
              where t.barber_id = p_barber and t.off_date = p_date
                and (t.start_time = '' or t.end_time = ''
                     or (v_min >= to_min(t.start_time) and v_min < to_min(t.end_time)))) then
    return false;
  end if;
  return true;
end $$;

create or replace function save_barber_schedule(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_role text; v_my text; v_barber text; d jsonb;
  v_wd int; v_work boolean; v_s text; v_e text;
begin
  v_role := app_assert(array['owner','manager','barber']);
  select id into v_my from barbers where user_id = auth.uid() limit 1;
  v_barber := coalesce(nullif(payload->>'barber_id', ''), v_my);
  if v_barber is null then
    raise exception 'Akun Anda belum ditautkan ke data barber. Hubungi owner.';
  end if;
  if v_role = 'barber' and v_barber is distinct from v_my then
    raise exception 'Anda hanya dapat mengatur jadwal Anda sendiri.';
  end if;
  if not exists (select 1 from barbers where id = v_barber) then
    raise exception 'Barber tidak ditemukan.';
  end if;
  if jsonb_typeof(payload->'days') is distinct from 'array' then
    raise exception 'Data jadwal tidak valid.';
  end if;

  for d in select value from jsonb_array_elements(payload->'days') loop
    v_wd := (d->>'weekday')::int;
    v_work := coalesce(d->>'is_working', 'true') <> 'false';
    v_s := coalesce(nullif(d->>'start_time', ''), '09:00');
    v_e := coalesce(nullif(d->>'end_time', ''), '21:00');
    if v_wd is null or v_wd < 0 or v_wd > 6 then raise exception 'Hari tidak valid.'; end if;
    if to_min(v_s) is null or to_min(v_e) is null then
      if v_work then raise exception 'Format jam tidak valid.'; end if;
      v_s := '09:00'; v_e := '21:00';
    end if;
    if v_work and to_min(v_s) >= to_min(v_e) then
      raise exception 'Jam mulai harus lebih awal dari jam selesai.';
    end if;
    insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time)
    values (v_barber, v_wd, v_work, v_s, v_e)
    on conflict (barber_id, weekday) do update
      set is_working = excluded.is_working, start_time = excluded.start_time, end_time = excluded.end_time;
  end loop;

  perform log_activity('SAVE_SCHEDULE', 'Memperbarui jadwal kerja barber ' || v_barber);
  return jsonb_build_object('success', true, 'message', 'Jadwal kerja berhasil disimpan.');
end $$;

create or replace function save_barber_time_off(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_role text; v_my text; v_barber text;
  v_id text := nullif(payload->>'id', '');
  v_date date;
  v_s text := coalesce(payload->>'start_time', '');
  v_e text := coalesce(payload->>'end_time', '');
  v_reason text := left(trim(coalesce(payload->>'reason', '')), 120);
  v_today date := (now() at time zone 'Asia/Jakarta')::date;
  v_cnt int;
begin
  v_role := app_assert(array['owner','manager','barber']);
  select id into v_my from barbers where user_id = auth.uid() limit 1;
  v_barber := coalesce(nullif(payload->>'barber_id', ''), v_my);
  if v_barber is null then
    raise exception 'Akun Anda belum ditautkan ke data barber. Hubungi owner.';
  end if;
  if v_role = 'barber' and v_barber is distinct from v_my then
    raise exception 'Anda hanya dapat mengatur jadwal Anda sendiri.';
  end if;
  if not exists (select 1 from barbers where id = v_barber) then
    raise exception 'Barber tidak ditemukan.';
  end if;

  begin
    v_date := (payload->>'off_date')::date;
  exception when others then
    raise exception 'Tanggal tidak valid.';
  end;
  if v_date is null or v_date < v_today then
    raise exception 'Tanggal libur tidak boleh di masa lalu.';
  end if;
  if (v_s = '') <> (v_e = '') then
    raise exception 'Isi jam mulai dan jam selesai, atau kosongkan keduanya untuk libur seharian.';
  end if;
  if v_s <> '' and (to_min(v_s) is null or to_min(v_e) is null or to_min(v_s) >= to_min(v_e)) then
    raise exception 'Jam mulai harus lebih awal dari jam selesai.';
  end if;

  if v_id is not null then
    update barber_time_off
       set off_date = v_date, start_time = v_s, end_time = v_e, reason = v_reason
     where id = v_id and barber_id = v_barber;
    if not found then raise exception 'Data libur tidak ditemukan.'; end if;
  else
    insert into barber_time_off(id, barber_id, off_date, start_time, end_time, reason)
    values (gen_id('OFF'), v_barber, v_date, v_s, v_e, v_reason);
  end if;

  select count(*) into v_cnt
    from appointments a
   where a.barber_id = v_barber and a.appointment_date = v_date and a.type = 'booking'
     and a.status in ('pending', 'confirmed')
     and (v_s = '' or (to_min(a.appointment_time) >= to_min(v_s) and to_min(a.appointment_time) < to_min(v_e)));

  return jsonb_build_object('success', true, 'conflicts', v_cnt,
    'message', 'Jadwal libur disimpan.' ||
      case when v_cnt > 0 then ' Perhatian: ada ' || v_cnt || ' booking aktif pada waktu tersebut, hubungi pelanggan untuk menjadwal ulang.' else '' end);
end $$;

create or replace function delete_barber_time_off(p_id text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_role text; v_my text; v_barber text;
begin
  v_role := app_assert(array['owner','manager','barber']);
  select barber_id into v_barber from barber_time_off where id = p_id;
  if v_barber is null then raise exception 'Data libur tidak ditemukan.'; end if;
  select id into v_my from barbers where user_id = auth.uid() limit 1;
  if v_role = 'barber' and v_barber is distinct from v_my then
    raise exception 'Anda hanya dapat mengatur jadwal Anda sendiri.';
  end if;
  delete from barber_time_off where id = p_id;
  return jsonb_build_object('success', true, 'message', 'Jadwal libur dihapus.');
end $$;

revoke all on function to_min(text), barber_available(text, date, text) from public, anon, authenticated;
revoke all on function save_barber_schedule(jsonb), save_barber_time_off(jsonb), delete_barber_time_off(text) from public, anon;
grant execute on function save_barber_schedule(jsonb), save_barber_time_off(jsonb), delete_barber_time_off(text) to authenticated;

update permissions set allowed_modules = allowed_modules || ',schedule'
 where role in ('manager', 'barber') and allowed_modules not like '%schedule%';
