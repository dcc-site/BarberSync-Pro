-- Slot booking dibuka oleh barber sendiri.
-- 1. Booking online (website pelanggan) hanya dapat dilakukan pada tanggal yang sudah
--    dibuka di "Slot Booking" (tabel barber_slot_days). Barber yang belum membuka slot
--    tetap tampil di website, tetapi ditandai belum menerima booking dan tidak dapat dipilih.
--    Jadwal kerja mingguan tetap berlaku untuk shift, POS, dan booking yang dicatat staf.
-- 2. Barber (dan manajer) boleh membuka/menghapus slot booking miliknya sendiri.
--    Owner tetap dapat mengatur slot booking semua barber. Jadwal kerja mingguan,
--    cabang, dan libur tetap hanya dapat diubah oleh Owner.

create or replace function barber_booking_open(p_barber text, p_date date) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from barber_slot_days where barber_id = p_barber and slot_date = p_date)
$$;
revoke all on function barber_booking_open(text, date) from public, anon, authenticated;

-- Daftar barber di website: semua barber yang ditempatkan di cabang tersebut pada tanggal itu,
-- dengan status: open = menerima booking, not_open = belum membuka slot booking, off = libur
create or replace function public_day_barbers(p_date date, p_branch text default null) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v_today date := (now() at time zone 'Asia/Jakarta')::date; v_br text := nullif(p_branch, '');
begin
  if p_date is null or p_date < v_today or p_date > v_today + 30 then return '[]'::jsonb; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name, 'specialty', x.specialty,
                                                       'status', x.status, 'open', x.status = 'open')
                                    order by (x.status = 'open') desc, x.name), '[]'::jsonb)
    from (
      select b.id, b.name, b.specialty,
             case
               when exists (select 1 from barber_time_off t where t.barber_id = b.id and t.off_date = p_date
                              and (t.start_time = '' or t.end_time = '')) then 'off'
               when barber_booking_open(b.id, p_date) then 'open'
               else 'not_open'
             end as status
        from barbers b
       where b.status <> 'off' and b.staff_role <> 'cashier'
         and (v_br is null or coalesce(barber_branch_on(b.id, p_date), v_br) = v_br)
    ) x);
end $$;
revoke all on function public_day_barbers(date, text) from public;
grant execute on function public_day_barbers(date, text) to anon, authenticated;

-- Daftar jam (dipakai website & aplikasi staf). p_require_open = true untuk website.
create or replace function barber_slot_list(p_barber_id text, p_date text, p_service_id text, p_require_open boolean) returns jsonb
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
  if p_require_open and not barber_booking_open(p_barber_id, v_date) then return '[]'::jsonb; end if;
  select * into w from barber_window(p_barber_id, v_date);
  if not w.working or w.ws is null or w.we is null then return '[]'::jsonb; end if;

  for m in select generate_series(w.ws, w.we - 1, v_step) loop
    t := lpad((m / 60)::text, 2, '0') || ':' || lpad(mod(m, 60)::text, 2, '0');
    v_ok := barber_can_take(p_barber_id, v_date, t, v_dur) and not (v_date = v_today and m <= v_now_min);
    res := res || jsonb_build_array(jsonb_build_object('t', t, 'ok', v_ok));
  end loop;
  return res;
end $$;
revoke all on function barber_slot_list(text, text, text, boolean) from public, anon, authenticated;

-- Website pelanggan: kosong bila barber belum membuka slot booking pada tanggal tersebut
create or replace function public_barber_slots(p_barber_id text, p_date text, p_service_id text default null) returns jsonb
language sql security definer set search_path = public, pg_temp as $$
  select barber_slot_list(p_barber_id, p_date, p_service_id, true)
$$;
revoke all on function public_barber_slots(text, text, text) from public;
grant execute on function public_barber_slots(text, text, text) to anon, authenticated;

-- Aplikasi staf (form booking): tetap mengikuti jadwal kerja mingguan
create or replace function staff_barber_slots(p_barber_id text, p_date text, p_service_id text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform app_assert(array['owner','manager','admin','barber']);
  return barber_slot_list(p_barber_id, p_date, p_service_id, false);
end $$;
revoke all on function staff_barber_slots(text, text, text) from public, anon;
grant execute on function staff_barber_slots(text, text, text) to authenticated;

-- Booking dari website ditolak bila barber belum membuka slot booking pada tanggal tersebut
do $do$
declare d text;
begin
  select pg_get_functiondef('public.public_create_booking(jsonb)'::regprocedure) into d;
  if position('barber_booking_open' in d) = 0 then
    if position($a$if not barber_slot_aligned(v_brb, v_date, v_time) then$a$ in d) = 0 then
      raise exception 'Anchor public_create_booking tidak ditemukan';
    end if;
    d := replace(d, $a$if not barber_slot_aligned(v_brb, v_date, v_time) then$a$,
      $b$if not barber_booking_open(v_brb, v_date) then
    raise exception 'Barber belum membuka jadwal booking pada tanggal tersebut. Silakan pilih tanggal atau barber lain.';
  end if;
  if not barber_slot_aligned(v_brb, v_date, v_time) then$b$);
    execute d;
  end if;
end $do$;

-- Barber & manajer boleh membuka/menghapus slot booking miliknya sendiri (Owner: semua barber)
do $do$
declare f text; d text;
  v_lock text := $a$
  if (select role from profiles where id = auth.uid()) is distinct from 'owner' then
    raise exception 'Hanya Owner yang dapat mengubah jadwal kerja. Hubungi Owner untuk perubahan jadwal.';
  end if;$a$;
begin
  foreach f in array array['save_barber_slot_day(jsonb)', 'delete_barber_slot_day(text,text)'] loop
    select pg_get_functiondef(('public.' || f)::regprocedure) into d;
    if position('slot booking Anda sendiri' in d) > 0 then continue; end if;
    if position(v_lock in d) = 0 then raise exception 'Anchor kunci Owner %', f; end if;
    d := replace(d, v_lock, '');
    if f like 'save%' then
      if position($a$if v_role = 'barber' and v_barber is distinct from v_my then$a$ in d) = 0 then raise exception 'Anchor %', f; end if;
      d := replace(d, $a$if v_role = 'barber' and v_barber is distinct from v_my then$a$,
                      $a$if v_role <> 'owner' and v_barber is distinct from v_my then$a$);
    else
      if position($a$if v_role = 'barber' and p_barber_id is distinct from v_my then$a$ in d) = 0 then raise exception 'Anchor %', f; end if;
      d := replace(d, $a$if v_role = 'barber' and p_barber_id is distinct from v_my then$a$,
                      $a$if v_role <> 'owner' and p_barber_id is distinct from v_my then$a$);
    end if;
    d := replace(d, $a$'Anda hanya dapat mengatur jadwal Anda sendiri.'$a$, $a$'Anda hanya dapat mengatur slot booking Anda sendiri.'$a$);
    execute d;
  end loop;
end $do$;
