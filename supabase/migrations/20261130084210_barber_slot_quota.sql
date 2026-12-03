-- Slot booking per tanggal (kuota): barber membuka N slot pada rentang jam tertentu
create table if not exists barber_slot_days (
  barber_id text not null,
  slot_date date not null,
  start_time text not null default '09:00',
  end_time text not null default '21:00',
  max_bookings int,                         -- kuota; null = tidak dibatasi
  note text not null default '',
  created_at text not null default now_wib(),
  primary key (barber_id, slot_date)
);
alter table barber_slot_days enable row level security;
revoke all on barber_slot_days from anon, authenticated;
grant select, insert, update, delete on barber_slot_days to service_role;

-- Kuota harian opsional pada jadwal mingguan
alter table barber_schedules add column if not exists max_bookings int;

-- Kuota & pemakaian pada tanggal tertentu (booking aktif + selesai; batal/dilewati tidak dihitung)
create or replace function barber_day_quota(p_barber text, p_date date, p_exclude text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare sd barber_slot_days%rowtype; v_q int; v_used int;
begin
  select * into sd from barber_slot_days where barber_id = p_barber and slot_date = p_date;
  if found then
    v_q := sd.max_bookings;
  else
    select max_bookings into v_q from barber_schedules
     where barber_id = p_barber and weekday = extract(dow from p_date)::int;
  end if;
  select count(*) into v_used from appointments a
   where a.barber_id = p_barber and a.appointment_date = p_date and a.type = 'booking'
     and a.status not in ('cancelled', 'skipped')
     and (p_exclude is null or a.id <> p_exclude);
  return jsonb_build_object('quota', v_q, 'used', v_used);
end $$;
revoke all on function barber_day_quota(text, date, text) from public, anon, authenticated;

-- Ketersediaan: jendela jam (slot tanggal khusus > jadwal mingguan > jam toko), libur, kuota, bentrok
create or replace function barber_can_take(p_barber text, p_date date, p_time text, p_dur int, p_exclude text default null)
returns boolean
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  sd barber_slot_days%rowtype;
  s barber_schedules%rowtype;
  v_dow int := extract(dow from p_date)::int;
  v_start int := to_min(p_time);
  v_dur int := greatest(coalesce(p_dur, 30), 5);
  v_end int;
  v_ws text; v_we text; v_q jsonb;
begin
  if v_start is null then return false; end if;
  v_end := v_start + v_dur;

  select * into sd from barber_slot_days where barber_id = p_barber and slot_date = p_date;
  if found then
    v_ws := sd.start_time; v_we := sd.end_time;
  else
    select * into s from barber_schedules where barber_id = p_barber and weekday = v_dow;
    if found then
      if not s.is_working then return false; end if;
      v_ws := s.start_time; v_we := s.end_time;
    else
      v_ws := coalesce(nullif((select value from shop_settings where key = 'booking_open_time'), ''), '09:00');
      v_we := coalesce(nullif((select value from shop_settings where key = 'booking_close_time'), ''), '21:00');
    end if;
  end if;
  if v_start < to_min(v_ws) or v_end > to_min(v_we) then return false; end if;

  if exists (select 1 from barber_time_off t
              where t.barber_id = p_barber and t.off_date = p_date
                and (t.start_time = '' or t.end_time = ''
                     or (v_start < to_min(t.end_time) and v_end > to_min(t.start_time)))) then
    return false;
  end if;

  v_q := barber_day_quota(p_barber, p_date, p_exclude);
  if (v_q->>'quota') is not null and (v_q->>'used')::int >= (v_q->>'quota')::int then
    return false;
  end if;

  if exists (select 1 from appointments a left join services sv on sv.id = a.service_id
              where a.barber_id = p_barber and a.appointment_date = p_date and a.type = 'booking'
                and a.status not in ('cancelled', 'done', 'skipped')
                and (p_exclude is null or a.id <> p_exclude)
                and v_start < to_min(a.appointment_time) + greatest(coalesce(a.duration_minutes, sv.duration_minutes, 30), 5)
                and v_end > to_min(a.appointment_time)) then
    return false;
  end if;
  return true;
end $$;

-- Info slot untuk halaman pelanggan: jam tidak tersedia + sisa kuota
create or replace function public_slot_info(p_barber_id text, p_date text, p_service_id text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_date date; m int; t text; res jsonb := '[]'::jsonb; v_q jsonb; v_quota int; v_used int;
  v_dur int := coalesce((select coalesce(booking_duration_minutes, duration_minutes) from services where id = p_service_id), 30);
  v_open text := coalesce(nullif((select value from shop_settings where key = 'booking_open_time'), ''), '09:00');
  v_close text := coalesce(nullif((select value from shop_settings where key = 'booking_close_time'), ''), '21:00');
  v_slot int := coalesce(nullif((select value from shop_settings where key = 'booking_slot_minutes'), '')::int, 30);
begin
  begin
    v_date := p_date::date;
  exception when others then
    return jsonb_build_object('unavailable', '[]'::jsonb, 'quota', null, 'used', 0, 'remaining', null, 'full', false);
  end;
  for m in select generate_series(to_min(v_open), to_min(v_close) - 1, greatest(v_slot, 5)) loop
    t := lpad((m / 60)::text, 2, '0') || ':' || lpad(mod(m, 60)::text, 2, '0');
    if not barber_can_take(p_barber_id, v_date, t, v_dur) then
      res := res || to_jsonb(t);
    end if;
  end loop;
  v_q := barber_day_quota(p_barber_id, v_date);
  v_quota := (v_q->>'quota')::int;
  v_used := (v_q->>'used')::int;
  return jsonb_build_object(
    'unavailable', res, 'quota', v_quota, 'used', v_used,
    'remaining', case when v_quota is null then null else greatest(v_quota - v_used, 0) end,
    'full', v_quota is not null and v_used >= v_quota);
end $$;
revoke all on function public_slot_info(text, text, text) from public;
grant execute on function public_slot_info(text, text, text) to anon, authenticated;

-- Jadwal mingguan: tambah kuota harian opsional
create or replace function save_barber_schedule(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_role text; v_my text; v_barber text; d jsonb;
  v_wd int; v_work boolean; v_s text; v_e text; v_max int;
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
    v_max := nullif(d->>'max_bookings', '')::numeric::int;
    if v_wd is null or v_wd < 0 or v_wd > 6 then raise exception 'Hari tidak valid.'; end if;
    if v_max is not null and (v_max < 1 or v_max > 100) then
      raise exception 'Kuota booking harian harus antara 1 dan 100 (kosongkan jika tidak dibatasi).';
    end if;
    if to_min(v_s) is null or to_min(v_e) is null then
      if v_work then raise exception 'Format jam tidak valid.'; end if;
      v_s := '09:00'; v_e := '21:00';
    end if;
    if v_work and to_min(v_s) >= to_min(v_e) then
      raise exception 'Jam mulai harus lebih awal dari jam selesai.';
    end if;
    insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, max_bookings)
    values (v_barber, v_wd, v_work, v_s, v_e, v_max)
    on conflict (barber_id, weekday) do update
      set is_working = excluded.is_working, start_time = excluded.start_time,
          end_time = excluded.end_time, max_bookings = excluded.max_bookings;
  end loop;

  perform log_activity('SAVE_SCHEDULE', 'Memperbarui jadwal kerja barber ' || v_barber);
  return jsonb_build_object('success', true, 'message', 'Jadwal kerja berhasil disimpan.');
end $$;

-- Buka slot booking pada tanggal tertentu dengan kuota
create or replace function save_barber_slot_day(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_role text; v_my text; v_barber text; v_date date; v_s text; v_e text; v_max int; v_note text; v_used int;
  v_today date := (now() at time zone 'Asia/Jakarta')::date;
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
    v_date := (payload->>'slot_date')::date;
  exception when others then
    raise exception 'Tanggal tidak valid.';
  end;
  if v_date is null or v_date < v_today then
    raise exception 'Tanggal slot tidak boleh di masa lalu.';
  end if;
  v_s := coalesce(nullif(payload->>'start_time', ''), '09:00');
  v_e := coalesce(nullif(payload->>'end_time', ''), '21:00');
  if to_min(v_s) is null or to_min(v_e) is null or to_min(v_s) >= to_min(v_e) then
    raise exception 'Jam mulai harus lebih awal dari jam selesai.';
  end if;
  v_max := nullif(payload->>'max_bookings', '')::numeric::int;
  if v_max is not null and (v_max < 1 or v_max > 100) then
    raise exception 'Jumlah slot booking harus antara 1 dan 100.';
  end if;
  v_note := left(trim(coalesce(payload->>'note', '')), 120);

  insert into barber_slot_days(barber_id, slot_date, start_time, end_time, max_bookings, note)
  values (v_barber, v_date, v_s, v_e, v_max, v_note)
  on conflict (barber_id, slot_date) do update
    set start_time = excluded.start_time, end_time = excluded.end_time,
        max_bookings = excluded.max_bookings, note = excluded.note;

  v_used := (barber_day_quota(v_barber, v_date)->>'used')::int;
  perform log_activity('SAVE_SLOT_DAY', 'Membuka slot booking ' || v_barber || ' tanggal ' || v_date);
  return jsonb_build_object('success', true, 'used', v_used,
    'message', 'Slot booking tanggal ' || v_date || ' disimpan.' ||
      case when v_max is not null and v_used > v_max
           then ' Perhatian: sudah ada ' || v_used || ' booking, melebihi kuota ' || v_max || '.' else '' end);
end $$;

create or replace function delete_barber_slot_day(p_barber_id text, p_date text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_role text; v_my text; v_date date;
begin
  v_role := app_assert(array['owner','manager','barber']);
  select id into v_my from barbers where user_id = auth.uid() limit 1;
  if v_role = 'barber' and p_barber_id is distinct from v_my then
    raise exception 'Anda hanya dapat mengatur jadwal Anda sendiri.';
  end if;
  begin
    v_date := p_date::date;
  exception when others then
    raise exception 'Tanggal tidak valid.';
  end;
  delete from barber_slot_days where barber_id = p_barber_id and slot_date = v_date;
  if not found then raise exception 'Data slot tidak ditemukan.'; end if;
  return jsonb_build_object('success', true, 'message', 'Slot booking tanggal tersebut dihapus.');
end $$;

revoke all on function save_barber_slot_day(jsonb), delete_barber_slot_day(text, text) from public, anon;
grant execute on function save_barber_slot_day(jsonb), delete_barber_slot_day(text, text) to authenticated;

-- Kirim data slot ke aplikasi
do $do$
declare d text;
begin
  select pg_get_functiondef('public.get_all_app_data()'::regprocedure) into d;
  if position('barberSlotDays' in d) = 0 then
    if position($a$'barberTimeOff', (select coalesce(jsonb_agg$a$ in d) = 0 then
      raise exception 'Anchor get_all_app_data tidak ditemukan';
    end if;
    d := replace(d, $a$'barberTimeOff', (select coalesce(jsonb_agg$a$,
      $b$'barberSlotDays', (select coalesce(jsonb_agg(to_jsonb(bd) order by bd.slot_date, bd.barber_id), '[]'::jsonb) from barber_slot_days bd where bd.slot_date >= (now() at time zone 'Asia/Jakarta')::date),
    'barberTimeOff', (select coalesce(jsonb_agg$b$);
    execute d;
  end if;
end $do$;

-- Pesan galat yang jelas saat kuota penuh
do $do$
declare d text;
begin
  select pg_get_functiondef('public.public_create_booking(jsonb)'::regprocedure) into d;
  if position('barber_day_quota' in d) = 0 then
    if position($a$if not barber_can_take(v_brb, v_date, v_time,$a$ in d) = 0 then
      raise exception 'Anchor public_create_booking tidak ditemukan';
    end if;
    d := replace(d, $a$if not barber_can_take(v_brb, v_date, v_time,$a$,
      $b$if coalesce((barber_day_quota(v_brb, v_date)->>'quota')::int, 2147483647) <= (barber_day_quota(v_brb, v_date)->>'used')::int then
    raise exception 'Maaf, slot booking barber pada tanggal tersebut sudah penuh. Silakan pilih tanggal lain.';
  end if;

  if not barber_can_take(v_brb, v_date, v_time,$b$);
    execute d;
  end if;
end $do$;

do $do$
declare d text;
begin
  select pg_get_functiondef('public.save_appointment(jsonb)'::regprocedure) into d;
  if position('slot penuh' in d) = 0 then
    d := replace(d, $a$(di luar jadwal kerja, libur, atau bentrok dengan booking lain)$a$,
                    $b$(di luar jadwal kerja, libur, slot penuh, atau bentrok dengan booking lain)$b$);
    execute d;
  end if;
end $do$;
