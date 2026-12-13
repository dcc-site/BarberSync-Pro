-- Jadwal booking mingguan per barber, terpisah dari jadwal kerja.
-- * Barber yang punya jadwal booking: hari, jam, dan kuota/hari booking ikut jadwal ini
--   (bukan jadwal kerja). Hari yang tidak dicentang tertutup untuk booking.
-- * Slot tanggal khusus (barber_slot_days) tetap mengalahkan jadwal booking.
-- * Libur / tidak tersedia (barber_time_off) tetap menutup booking.
-- * Barber tanpa jadwal booking: perilaku lama tetap (slot tanggal khusus, atau jadwal kerja
--   bila pengaturan booking_auto_open menyala).

create table if not exists barber_booking_schedules (
  barber_id text not null,
  weekday int not null check (weekday between 0 and 6),
  is_open boolean not null default true,
  start_time text not null default '09:00',
  end_time text not null default '21:00',
  max_bookings int check (max_bookings is null or max_bookings between 1 and 100),
  tenant_id text not null default app_tenant_id() references tenants(id),
  primary key (barber_id, weekday),
  foreign key (tenant_id, barber_id) references barbers(tenant_id, id) on delete cascade
);
alter table barber_booking_schedules enable row level security;
revoke all on barber_booking_schedules from anon, authenticated;
grant select, insert, update, delete on barber_booking_schedules to service_role;
grant select, insert, update, delete on barber_booking_schedules to barbersync_app;
drop policy if exists tenant_isolation on barber_booking_schedules;
create policy tenant_isolation on barber_booking_schedules to barbersync_app
  using (tenant_id = (select app_tenant_id())) with check (tenant_id = (select app_tenant_id()));

-- Jendela booking barber pada tanggal: slot tanggal khusus > jadwal booking > jadwal kerja
create or replace function public.barber_window(p_barber text, p_date date, out ws int, out we int, out working boolean)
 language plpgsql stable security definer set search_path to 'public', 'pg_temp'
as $function$
declare s barber_schedules%rowtype; sd barber_slot_days%rowtype; bk barber_booking_schedules%rowtype;
begin
  select * into sd from barber_slot_days where barber_id = p_barber and slot_date = p_date;
  if found then
    working := true;
    ws := to_min(sd.start_time);
    we := to_min(sd.end_time);
    return;
  end if;
  if exists (select 1 from barber_booking_schedules where barber_id = p_barber) then
    select * into bk from barber_booking_schedules where barber_id = p_barber and weekday = extract(dow from p_date)::int;
    working := coalesce(bk.is_open, false);
    ws := to_min(bk.start_time);
    we := to_min(bk.end_time);
    return;
  end if;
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
end $function$;

-- Booking online terbuka: slot tanggal khusus, atau hari buka di jadwal booking,
-- atau (barber tanpa jadwal booking) hari kerja bila booking_auto_open menyala
create or replace function public.barber_booking_open(p_barber text, p_date date)
 returns boolean language sql stable security definer set search_path to 'public', 'pg_temp'
as $function$
  select exists (select 1 from barber_slot_days where barber_id = p_barber and slot_date = p_date)
      or (exists (select 1 from barber_booking_schedules where barber_id = p_barber)
          and coalesce((select w.working from barber_window(p_barber, p_date) w), false))
      or (not exists (select 1 from barber_booking_schedules where barber_id = p_barber)
          and coalesce((select value from shop_settings where key = 'booking_auto_open'), '') = 'true'
          and coalesce((select w.working from barber_window(p_barber, p_date) w), false))
$function$;

create or replace function public.barber_day_quota(p_barber text, p_date date, p_exclude text default null::text)
 returns jsonb language plpgsql security definer set search_path to 'public', 'pg_temp'
as $function$
declare sd barber_slot_days%rowtype; v_q int; v_used int;
begin
  select * into sd from barber_slot_days where barber_id = p_barber and slot_date = p_date;
  if found then
    v_q := sd.max_bookings;
  elsif exists (select 1 from barber_booking_schedules where barber_id = p_barber) then
    select max_bookings into v_q from barber_booking_schedules
     where barber_id = p_barber and weekday = extract(dow from p_date)::int;
  else
    select max_bookings into v_q from barber_schedules
     where barber_id = p_barber and weekday = extract(dow from p_date)::int;
  end if;
  select count(*) into v_used from appointments a
   where a.barber_id = p_barber and a.appointment_date = p_date and a.type = 'booking'
     and a.status not in ('cancelled', 'skipped')
     and (p_exclude is null or a.id <> p_exclude)
     and not (a.dp_status = 'unpaid' and a.dp_due_at < now());
  return jsonb_build_object('quota', v_q, 'used', v_used);
end $function$;

create or replace function public.barber_can_take(p_barber text, p_date date, p_time text, p_dur integer, p_exclude text default null::text)
 returns boolean language plpgsql security definer set search_path to 'public', 'pg_temp'
as $function$
declare
  w record;
  v_start int := to_min(p_time);
  v_dur int := greatest(coalesce(p_dur, 30), 5);
  v_end int;
  v_q jsonb;
begin
  if v_start is null then return false; end if;
  v_end := v_start + v_dur;

  select * into w from barber_window(p_barber, p_date);
  if not coalesce(w.working, false) or w.ws is null or w.we is null then return false; end if;
  if v_start < w.ws or v_end > w.we then return false; end if;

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
                and not (a.dp_status = 'unpaid' and a.dp_due_at < now())
                and v_start < to_min(a.appointment_time) + greatest(coalesce(a.duration_minutes, sv.duration_minutes, 30), 5)
                and v_end > to_min(a.appointment_time)) then
    return false;
  end if;
  return true;
end $function$;

-- Simpan jadwal booking mingguan. payload: {barber_id, days:[{weekday,is_open,start_time,end_time,max_bookings}]}
-- atau {barber_id, clear:true} untuk kembali ke cara lama. Owner untuk semua barber;
-- barber dan manajer hanya untuk dirinya sendiri (sama seperti slot tanggal khusus).
create or replace function public.save_barber_booking_schedule(payload jsonb)
 returns jsonb language plpgsql security definer set search_path to 'public', 'pg_temp'
as $function$
declare
  v_role text; v_my text; v_barber text; d jsonb; v_wd int; v_open boolean; v_s text; v_e text; v_max int; v_n int := 0;
begin
  v_role := app_assert(array['owner','manager','barber']);
  perform require_module('booking_slots');
  select id into v_my from barbers where user_id = auth.uid() limit 1;
  v_barber := coalesce(nullif(payload->>'barber_id', ''), v_my);
  if v_barber is null then
    raise exception 'Akun Anda belum ditautkan ke data barber. Hubungi owner.';
  end if;
  if v_role <> 'owner' and v_barber is distinct from v_my then
    raise exception 'Anda hanya dapat mengatur jadwal booking Anda sendiri.';
  end if;
  if not exists (select 1 from barbers where id = v_barber) then
    raise exception 'Barber tidak ditemukan.';
  end if;

  if coalesce(payload->>'clear', '') = 'true' then
    delete from barber_booking_schedules where barber_id = v_barber;
    perform log_activity('SAVE_BOOKING_SCHEDULE', 'Menghapus jadwal booking barber ' || v_barber);
    return jsonb_build_object('success', true, 'message', 'Jadwal booking dihapus. Booking online kembali mengikuti pengaturan sebelumnya.');
  end if;

  if jsonb_typeof(payload->'days') is distinct from 'array' then
    raise exception 'Data jadwal booking tidak valid.';
  end if;
  for d in select value from jsonb_array_elements(payload->'days') loop
    v_wd := nullif(d->>'weekday', '')::int;
    if v_wd is null or v_wd < 0 or v_wd > 6 then raise exception 'Hari tidak valid.'; end if;
    v_open := coalesce(d->>'is_open', 'true') <> 'false';
    v_s := coalesce(nullif(d->>'start_time', ''), '09:00');
    v_e := coalesce(nullif(d->>'end_time', ''), '21:00');
    v_max := nullif(d->>'max_bookings', '')::numeric::int;
    if v_max is not null and (v_max < 1 or v_max > 100) then
      raise exception 'Kuota booking harian harus antara 1 dan 100 (kosongkan jika tidak dibatasi).';
    end if;
    if to_min(v_s) is null or to_min(v_e) is null then
      if v_open then raise exception 'Format jam tidak valid.'; end if;
      v_s := '09:00'; v_e := '21:00';
    end if;
    if v_open and to_min(v_s) >= to_min(v_e) then
      raise exception 'Jam mulai booking harus lebih awal dari jam selesai (%).',
        (array['Minggu','Senin','Selasa','Rabu','Kamis','Jumat','Sabtu'])[v_wd + 1];
    end if;
    if v_open then v_n := v_n + 1; end if;
    insert into barber_booking_schedules(barber_id, weekday, is_open, start_time, end_time, max_bookings)
    values (v_barber, v_wd, v_open, v_s, v_e, v_max)
    on conflict (barber_id, weekday) do update
      set is_open = excluded.is_open, start_time = excluded.start_time,
          end_time = excluded.end_time, max_bookings = excluded.max_bookings;
  end loop;

  perform log_activity('SAVE_BOOKING_SCHEDULE', 'Memperbarui jadwal booking barber ' || v_barber);
  return jsonb_build_object('success', true, 'message',
    case when v_n = 0 then 'Jadwal booking disimpan. Semua hari tertutup, pelanggan tidak bisa booking online kecuali pada slot tanggal khusus.'
         else 'Jadwal booking disimpan: booking online buka ' || v_n || ' hari per minggu.' end);
end $function$;
alter function public.save_barber_booking_schedule(jsonb) owner to barbersync_app;
revoke all on function public.save_barber_booking_schedule(jsonb) from public, anon;
grant execute on function public.save_barber_booking_schedule(jsonb) to authenticated, barbersync_app;

-- Data aplikasi: sertakan jadwal booking
create or replace function pg_temp.tambal(p_fn text, p_old text, p_new text) returns void
language plpgsql as $f$
declare d text := pg_get_functiondef(p_fn::regprocedure);
begin
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor % tidak ditemukan / tidak unik: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $f$;
select pg_temp.tambal('public.get_all_app_data()',
  $a$    'barberSlotDays', (select$a$,
  $b$    'barberBookingSchedules', (select coalesce(jsonb_agg(to_jsonb(bb) order by bb.barber_id, bb.weekday), '[]'::jsonb) from barber_booking_schedules bb),
    'barberSlotDays', (select$b$);
