-- 1) Kirim jadwal & libur barber ke aplikasi (get_all_app_data)
do $do$
declare d text;
begin
  select pg_get_functiondef('public.get_all_app_data()'::regprocedure) into d;
  if position('barberSchedules' in d) = 0 then
    if position($a$'settings', (select coalesce(jsonb_object_agg$a$ in d) = 0 then
      raise exception 'Anchor get_all_app_data tidak ditemukan';
    end if;
    d := replace(d, $a$'settings', (select coalesce(jsonb_object_agg$a$,
      $b$'barberSchedules', (select coalesce(jsonb_agg(to_jsonb(bs) order by bs.barber_id, bs.weekday), '[]'::jsonb) from barber_schedules bs),
    'barberTimeOff', (select coalesce(jsonb_agg(to_jsonb(bt) order by bt.off_date, bt.start_time), '[]'::jsonb) from barber_time_off bt where bt.off_date >= (now() at time zone 'Asia/Jakarta')::date),
    'settings', (select coalesce(jsonb_object_agg$b$);
    execute d;
  end if;
end $do$;

-- 2) Booking oleh staf juga mengikuti jadwal kerja barber (save_appointment)
do $do$
declare d text;
begin
  select pg_get_functiondef('public.save_appointment(jsonb)'::regprocedure) into d;
  if position('barber_available' in d) = 0 then
    if position($a$if v_type = 'booking' then$a$ in d) = 0 then
      raise exception 'Anchor save_appointment tidak ditemukan';
    end if;
    d := replace(d, $a$if v_type = 'booking' then$a$,
      $b$if v_type = 'booking' and not barber_available(payload->>'barber_id', v_date, v_time) then
    raise exception 'Barber tidak bertugas pada tanggal/jam tersebut sesuai jadwal kerjanya.';
  end if;

  if v_type = 'booking' then$b$);
    execute d;
  end if;
end $do$;

-- 3) Booking pelanggan (website) juga mengikuti jadwal kerja barber
do $do$
declare d text;
begin
  select pg_get_functiondef('public.public_create_booking(jsonb)'::regprocedure) into d;
  if position('barber_available' in d) = 0 then
    if position($a$perform pg_advisory_xact_lock(hashtext('bs_appointment'));$a$ in d) = 0 then
      raise exception 'Anchor public_create_booking tidak ditemukan';
    end if;
    d := replace(d, $a$perform pg_advisory_xact_lock(hashtext('bs_appointment'));$a$,
      $b$if not barber_available(v_brb, v_date, v_time) then
    raise exception 'Barber tidak bertugas pada tanggal/jam tersebut. Silakan pilih jam lain.';
  end if;

  perform pg_advisory_xact_lock(hashtext('bs_appointment'));$b$);
    execute d;
  end if;
end $do$;

-- 4) Daftar jam yang TIDAK tersedia untuk halaman booking pelanggan
--    (sudah dipesan, di luar jam kerja barber, hari libur, atau jam libur)
create or replace function public_taken_slots(p_barber_id text, p_date text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_date date; m int; t text; res jsonb := '[]'::jsonb;
  v_open text := coalesce(nullif((select value from shop_settings where key = 'booking_open_time'), ''), '09:00');
  v_close text := coalesce(nullif((select value from shop_settings where key = 'booking_close_time'), ''), '21:00');
  v_slot int := coalesce(nullif((select value from shop_settings where key = 'booking_slot_minutes'), '')::int, 30);
begin
  begin
    v_date := p_date::date;
  exception when others then
    return '[]'::jsonb;
  end;
  for m in select generate_series(to_min(v_open), to_min(v_close) - 1, greatest(v_slot, 5)) loop
    t := lpad((m / 60)::text, 2, '0') || ':' || lpad(mod(m, 60)::text, 2, '0');
    if not barber_available(p_barber_id, v_date, t)
       or exists (select 1 from appointments a
                   where a.barber_id = p_barber_id and a.appointment_date = v_date
                     and a.appointment_time = t and a.type = 'booking'
                     and a.status not in ('cancelled', 'done', 'skipped')) then
      res := res || to_jsonb(t);
    end if;
  end loop;
  return res;
end $$;
