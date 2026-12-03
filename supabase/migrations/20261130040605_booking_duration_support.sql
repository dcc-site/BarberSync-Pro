-- Durasi khusus booking: kosong (null) = sama dengan durasi biasa
alter table services add column if not exists booking_duration_minutes int;
-- Durasi yang dikunci saat booking dibuat
alter table appointments add column if not exists duration_minutes int;

create or replace function appointments_set_price() returns trigger
language plpgsql security definer set search_path = public, pg_temp as $$
declare s services%rowtype;
begin
  if new.type = 'booking' then
    if tg_op = 'INSERT' or new.price is null or new.duration_minutes is null
       or new.service_id is distinct from old.service_id or old.type is distinct from 'booking' then
      select * into s from services where id = new.service_id;
      if found then
        new.price := coalesce(s.booking_price, s.price);
        new.duration_minutes := coalesce(s.booking_duration_minutes, s.duration_minutes);
      end if;
    end if;
  else
    new.price := null;            -- walk-in memakai harga normal di kasir
    new.duration_minutes := null;
  end if;
  return new;
end $$;

-- Apakah barber dapat menerima booking sepanjang durasi tertentu?
-- Cek: hari kerja & jam kerja (termasuk jam selesai), libur, dan bentrok dengan booking lain.
create or replace function barber_can_take(p_barber text, p_date date, p_time text, p_dur int, p_exclude text default null)
returns boolean
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  s barber_schedules%rowtype;
  v_dow int := extract(dow from p_date)::int;
  v_start int := to_min(p_time);
  v_dur int := greatest(coalesce(p_dur, 30), 5);
  v_end int;
  v_ws text; v_we text;
begin
  if v_start is null then return false; end if;
  v_end := v_start + v_dur;

  select * into s from barber_schedules where barber_id = p_barber and weekday = v_dow;
  if found then
    if not s.is_working then return false; end if;
    v_ws := s.start_time; v_we := s.end_time;
  else
    v_ws := coalesce(nullif((select value from shop_settings where key = 'booking_open_time'), ''), '09:00');
    v_we := coalesce(nullif((select value from shop_settings where key = 'booking_close_time'), ''), '21:00');
  end if;
  if v_start < to_min(v_ws) or v_end > to_min(v_we) then return false; end if;

  if exists (select 1 from barber_time_off t
              where t.barber_id = p_barber and t.off_date = p_date
                and (t.start_time = '' or t.end_time = ''
                     or (v_start < to_min(t.end_time) and v_end > to_min(t.start_time)))) then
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
revoke all on function barber_can_take(text, date, text, int, text) from public, anon, authenticated;

-- Jam tidak tersedia untuk halaman pelanggan, sesuai durasi layanan yang dipilih
drop function if exists public_taken_slots(text, text);
create or replace function public_taken_slots(p_barber_id text, p_date text, p_service_id text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_date date; m int; t text; res jsonb := '[]'::jsonb;
  v_dur int := coalesce((select coalesce(booking_duration_minutes, duration_minutes) from services where id = p_service_id), 30);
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
    if not barber_can_take(p_barber_id, v_date, t, v_dur) then
      res := res || to_jsonb(t);
    end if;
  end loop;
  return res;
end $$;
revoke all on function public_taken_slots(text, text, text) from public;
grant execute on function public_taken_slots(text, text, text) to anon, authenticated;

-- save_service: tambah booking_duration_minutes
create or replace function save_service(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id text := nullif(payload->>'id', '');
  v_dur int := coalesce(nullif(payload->>'duration_minutes', '')::numeric, 30);
  v_bdur int := nullif(payload->>'booking_duration_minutes', '')::numeric;
  v_price numeric := coalesce(nullif(payload->>'price', '')::numeric, 0);
  v_bprice numeric := nullif(payload->>'booking_price', '')::numeric;
  v_active boolean := coalesce(payload->>'is_active', 'true') <> 'false';
begin
  perform app_assert(array['owner','manager']);
  if trim(coalesce(payload->>'name', '')) = '' then raise exception 'Nama layanan wajib diisi.'; end if;
  if v_dur <= 0 or v_price < 0 then raise exception 'Durasi harus lebih dari 0 dan harga tidak boleh negatif.'; end if;
  if v_bprice is not null and v_bprice < 0 then raise exception 'Harga booking tidak boleh negatif.'; end if;
  if v_bdur is not null and (v_bdur < 5 or v_bdur > 600) then raise exception 'Durasi booking harus antara 5 dan 600 menit.'; end if;

  if v_id is not null then
    update services set name = trim(payload->>'name'), category = coalesce(nullif(payload->>'category', ''), 'Haircut'),
           duration_minutes = v_dur, booking_duration_minutes = v_bdur, price = v_price, booking_price = v_bprice, is_active = v_active
     where id = v_id;
    if not found then raise exception 'Layanan tidak ditemukan.'; end if;
    return jsonb_build_object('success', true, 'message', 'Layanan berhasil diperbarui.');
  end if;

  insert into services(id, name, category, duration_minutes, booking_duration_minutes, price, booking_price, is_active)
  values (gen_id('SRV'), trim(payload->>'name'), coalesce(nullif(payload->>'category', ''), 'Haircut'), v_dur, v_bdur, v_price, v_bprice, v_active);
  return jsonb_build_object('success', true, 'message', 'Layanan baru berhasil ditambahkan.');
end $$;

-- public_booking_options: sertakan booking_duration_minutes
do $do$
declare d text;
begin
  select pg_get_functiondef('public.public_booking_options()'::regprocedure) into d;
  if position('booking_duration_minutes' in d) = 0 then
    if position($a$'booking_price', s.booking_price)$a$ in d) = 0 then
      raise exception 'Anchor public_booking_options tidak ditemukan';
    end if;
    d := replace(d, $a$'booking_price', s.booking_price)$a$,
                    $b$'booking_price', s.booking_price, 'booking_duration_minutes', s.booking_duration_minutes)$b$);
    execute d;
  end if;
end $do$;

-- public_create_booking: cek ketersediaan sepanjang durasi layanan
do $do$
declare d text;
begin
  select pg_get_functiondef('public.public_create_booking(jsonb)'::regprocedure) into d;
  if position('barber_can_take' in d) = 0 then
    if position($a$if not barber_available(v_brb, v_date, v_time) then$a$ in d) = 0 then
      raise exception 'Anchor public_create_booking tidak ditemukan';
    end if;
    d := replace(d, $a$if not barber_available(v_brb, v_date, v_time) then$a$,
      $b$if not barber_can_take(v_brb, v_date, v_time,
           coalesce((select coalesce(booking_duration_minutes, duration_minutes) from services where id = v_srv), 30)) then$b$);
    d := replace(d, $a$Barber tidak bertugas pada tanggal/jam tersebut. Silakan pilih jam lain.$a$,
                    $b$Jam tersebut tidak tersedia untuk durasi layanan ini. Silakan pilih jam lain.$b$);
    execute d;
  end if;
end $do$;

-- save_appointment (booking manual staf): cek sepanjang durasi layanan
do $do$
declare d text;
begin
  select pg_get_functiondef('public.save_appointment(jsonb)'::regprocedure) into d;
  if position('barber_can_take' in d) = 0 then
    if position($a$not barber_available(payload->>'barber_id', v_date, v_time) then$a$ in d) = 0 then
      raise exception 'Anchor save_appointment tidak ditemukan';
    end if;
    d := replace(d, $a$not barber_available(payload->>'barber_id', v_date, v_time) then$a$,
      $b$not barber_can_take(payload->>'barber_id', v_date, v_time,
           coalesce((select coalesce(booking_duration_minutes, duration_minutes) from services where id = payload->>'service_id'), 30), v_id) then$b$);
    d := replace(d, $a$Barber tidak bertugas pada tanggal/jam tersebut sesuai jadwal kerjanya.$a$,
                    $b$Barber tidak tersedia pada tanggal/jam tersebut (di luar jadwal kerja, libur, atau bentrok dengan booking lain).$b$);
    execute d;
  end if;
end $do$;
