-- Jarak antar slot per barber (menit). Kosong (null) = ikut pengaturan toko (default 30).
alter table barbers add column if not exists booking_slot_minutes int;

create or replace function barber_slot_step(p_barber text) returns int
language sql stable security definer set search_path = public, pg_temp as $$
  select greatest(5, coalesce(
    (select booking_slot_minutes from barbers where id = p_barber),
    nullif((select value from shop_settings where key = 'booking_slot_minutes'), '')::int,
    30))
$$;

-- Jendela kerja barber pada tanggal tertentu: jam mulai, jam selesai (menit), dan apakah bekerja
create or replace function barber_window(p_barber text, p_date date, out ws int, out we int, out working boolean)
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare s barber_schedules%rowtype;
begin
  select * into s from barber_schedules where barber_id = p_barber and weekday = extract(dow from p_date)::int;
  if found then
    working := s.is_working;
    ws := to_min(s.start_time);
    we := to_min(s.end_time);
  else
    working := true;
    ws := to_min(coalesce(nullif((select value from shop_settings where key = 'booking_open_time'), ''), '09:00'));
    we := to_min(coalesce(nullif((select value from shop_settings where key = 'booking_close_time'), ''), '21:00'));
  end if;
end $$;

-- Apakah jam sesuai grid slot barber (mulai dari jam masuk, kelipatan jarak slot)?
create or replace function barber_slot_aligned(p_barber text, p_date date, p_time text) returns boolean
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare w record; v_min int := to_min(p_time); v_step int := barber_slot_step(p_barber);
begin
  if v_min is null then return false; end if;
  select * into w from barber_window(p_barber, p_date);
  if not w.working or w.ws is null or w.we is null then return false; end if;
  return v_min >= w.ws and v_min < w.we and mod(v_min - w.ws, v_step) = 0;
end $$;

-- Daftar slot untuk halaman pelanggan: [{t:'10:00', ok:true}, ...] sesuai slot & jadwal barber
create or replace function public_barber_slots(p_barber_id text, p_date text, p_service_id text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_date date; w record; m int; t text; res jsonb := '[]'::jsonb;
  v_step int := barber_slot_step(p_barber_id);
  v_dur int := coalesce((select coalesce(booking_duration_minutes, duration_minutes) from services where id = p_service_id), 30);
  v_today date := (now() at time zone 'Asia/Jakarta')::date;
  v_now_min int := extract(hour from (now() at time zone 'Asia/Jakarta'))::int * 60
                 + extract(minute from (now() at time zone 'Asia/Jakarta'))::int;
  v_ok boolean;
begin
  begin
    v_date := p_date::date;
  exception when others then
    return '[]'::jsonb;
  end;
  select * into w from barber_window(p_barber_id, v_date);
  if not w.working or w.ws is null or w.we is null then return '[]'::jsonb; end if;

  for m in select generate_series(w.ws, w.we - 1, v_step) loop
    t := lpad((m / 60)::text, 2, '0') || ':' || lpad(mod(m, 60)::text, 2, '0');
    v_ok := barber_can_take(p_barber_id, v_date, t, v_dur) and not (v_date = v_today and m <= v_now_min);
    res := res || jsonb_build_array(jsonb_build_object('t', t, 'ok', v_ok));
  end loop;
  return res;
end $$;
revoke all on function public_barber_slots(text, text, text) from public;
grant execute on function public_barber_slots(text, text, text) to anon, authenticated;

-- Barber mengatur jarak slot miliknya (owner/manager bisa untuk barber mana pun)
create or replace function save_barber_slot(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_role text; v_my text; v_barber text; v_slot int := nullif(payload->>'slot_minutes', '')::int;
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
  if v_slot is not null and v_slot not in (10, 15, 20, 30, 45, 60, 90, 120) then
    raise exception 'Jarak slot harus salah satu dari 10, 15, 20, 30, 45, 60, 90, atau 120 menit.';
  end if;
  update barbers set booking_slot_minutes = v_slot where id = v_barber;
  if not found then raise exception 'Barber tidak ditemukan.'; end if;
  perform log_activity('SAVE_SLOT', 'Mengatur jarak slot booking barber ' || v_barber || ' menjadi ' || coalesce(v_slot::text, 'default') || ' menit');
  return jsonb_build_object('success', true, 'message', 'Jarak slot booking berhasil disimpan.');
end $$;
revoke all on function save_barber_slot(jsonb) from public, anon;
grant execute on function save_barber_slot(jsonb) to authenticated;

revoke all on function barber_slot_step(text), barber_window(text, date), barber_slot_aligned(text, date, text) from public, anon, authenticated;

-- Booking pelanggan harus sesuai grid slot barber
do $do$
declare d text;
begin
  select pg_get_functiondef('public.public_create_booking(jsonb)'::regprocedure) into d;
  if position('barber_slot_aligned' in d) = 0 then
    if position($a$if v_min < v_omin or v_min >= v_cmin or mod(v_min - v_omin, greatest(v_slot, 5)) <> 0 then$a$ in d) = 0 then
      raise exception 'Anchor public_create_booking tidak ditemukan';
    end if;
    d := replace(d, $a$if v_min < v_omin or v_min >= v_cmin or mod(v_min - v_omin, greatest(v_slot, 5)) <> 0 then$a$,
                    $b$if not barber_slot_aligned(v_brb, v_date, v_time) then$b$);
    d := replace(d, $a$Jam booking di luar jam operasional.$a$, $b$Jam booking tidak sesuai slot jadwal barber.$b$);
    execute d;
  end if;
end $do$;
