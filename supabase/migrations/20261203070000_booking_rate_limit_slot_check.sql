-- =========================================================================
-- Booking: pembatas spam per pengunjung + jam booking manual wajib sesuai slot
-- =========================================================================

-- 1) Log booking online per IP (hanya bisa dibaca/ditulis lewat fungsi SECURITY DEFINER)
create table if not exists public.booking_rate_log (
  id bigserial primary key,
  ip text not null,
  phone text,
  created_at timestamptz not null default now()
);
create index if not exists booking_rate_log_ip_time on public.booking_rate_log (ip, created_at);
create index if not exists booking_rate_log_time on public.booking_rate_log (created_at);
alter table public.booking_rate_log enable row level security;
revoke all on public.booking_rate_log from anon, authenticated;
revoke all on sequence public.booking_rate_log_id_seq from anon, authenticated;

-- IP pengunjung dari header Cloudflare (tidak bisa dipalsukan klien), cadangan x-forwarded-for
create or replace function public.request_client_ip()
returns text
language sql
stable
set search_path to 'public', 'pg_temp'
as $$
  select nullif(trim(coalesce(
    current_setting('request.headers', true)::jsonb->>'cf-connecting-ip',
    split_part(current_setting('request.headers', true)::jsonb->>'x-forwarded-for', ',', 1)
  )), '')
$$;
revoke all on function public.request_client_ip() from public, anon, authenticated;

-- 2) Jendela kerja barber kini juga memperhitungkan Slot Booking per tanggal
--    (sebelumnya hanya jadwal mingguan, sehingga slot tanggal khusus tidak muncul
--    di halaman booking bila hari itu biasanya libur).
create or replace function public.barber_window(p_barber text, p_date date, out ws integer, out we integer, out working boolean)
returns record
language plpgsql
stable security definer
set search_path to 'public', 'pg_temp'
as $function$
declare s barber_schedules%rowtype; sd barber_slot_days%rowtype;
begin
  select * into sd from barber_slot_days where barber_id = p_barber and slot_date = p_date;
  if found then
    working := true;
    ws := to_min(sd.start_time);
    we := to_min(sd.end_time);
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

-- 3) Booking online: batas per IP menggantikan batas global 40/jam
create or replace function public.public_create_booking(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_name text := trim(coalesce(payload->>'name', ''));
  v_phone text := norm_phone(payload->>'phone');
  v_srv text := coalesce(payload->>'service_id', '');
  v_brb text := coalesce(payload->>'barber_id', '');
  v_time text := coalesce(payload->>'time', '');
  v_notes text := left(trim(coalesce(payload->>'notes', '')), 200);
  v_ip text := request_client_ip();
  v_date date;
  v_today date := (now() at time zone 'Asia/Jakarta')::date;
  v_now_min int := extract(hour from (now() at time zone 'Asia/Jakarta'))::int * 60
                 + extract(minute from (now() at time zone 'Asia/Jakarta'))::int;
  v_min int;
  v_cust text; v_next int; v_queue text; v_cnt int;
begin
  if coalesce(payload->>'website', '') <> '' then
    raise exception 'Permintaan tidak valid.';
  end if;
  if char_length(v_name) < 2 or char_length(v_name) > 60 then
    raise exception 'Nama harus diisi (2-60 karakter).';
  end if;
  if char_length(v_phone) < 9 or char_length(v_phone) > 15 then
    raise exception 'Nomor WhatsApp tidak valid.';
  end if;
  begin
    v_date := (payload->>'date')::date;
  exception when others then
    raise exception 'Tanggal tidak valid.';
  end;
  if v_date is null or v_date < v_today or v_date > v_today + 30 then
    raise exception 'Tanggal booking harus antara hari ini sampai 30 hari ke depan.';
  end if;
  if v_time !~ '^[0-2][0-9]:[0-5][0-9]$' then
    raise exception 'Jam booking tidak valid.';
  end if;

  v_min := split_part(v_time, ':', 1)::int * 60 + split_part(v_time, ':', 2)::int;
  if not barber_slot_aligned(v_brb, v_date, v_time) then
    raise exception 'Jam booking tidak sesuai slot jadwal barber.';
  end if;
  if v_date = v_today and v_min <= v_now_min then
    raise exception 'Jam tersebut sudah lewat. Pilih jam lain.';
  end if;

  if not exists (select 1 from services where id = v_srv and is_active) then
    raise exception 'Layanan tidak tersedia.';
  end if;
  if not exists (select 1 from barbers where id = v_brb and status <> 'off' and staff_role <> 'cashier') then
    raise exception 'Barber tidak tersedia.';
  end if;

  if coalesce((barber_day_quota(v_brb, v_date)->>'quota')::int, 2147483647) <= (barber_day_quota(v_brb, v_date)->>'used')::int then
    raise exception 'Maaf, slot booking barber pada tanggal tersebut sudah penuh. Silakan pilih tanggal lain.';
  end if;

  if not barber_can_take(v_brb, v_date, v_time,
           coalesce((select coalesce(booking_duration_minutes, duration_minutes) from services where id = v_srv), 30)) then
    raise exception 'Jam tersebut tidak tersedia untuk durasi layanan ini. Silakan pilih jam lain.';
  end if;

  perform pg_advisory_xact_lock(hashtext('bs_appointment'));

  -- Pembatas spam: per pengunjung (IP), bukan global, agar satu orang
  -- tidak bisa menutup booking online untuk semua pelanggan.
  delete from booking_rate_log where created_at < now() - interval '2 days';
  if v_ip is not null then
    select count(*) into v_cnt from booking_rate_log where ip = v_ip and created_at >= now() - interval '1 hour';
    if v_cnt >= 5 then
      raise exception 'Terlalu banyak booking dari perangkat ini. Silakan coba lagi 1 jam lagi atau hubungi barbershop.';
    end if;
    select count(*) into v_cnt from booking_rate_log where ip = v_ip and created_at >= now() - interval '1 day';
    if v_cnt >= 10 then
      raise exception 'Batas booking harian dari perangkat ini tercapai. Silakan hubungi barbershop.';
    end if;
  end if;
  -- Pengaman terakhir terhadap serangan besar dari banyak perangkat sekaligus.
  select count(*) into v_cnt from booking_rate_log where created_at >= now() - interval '1 hour';
  if v_cnt >= 300 then
    raise exception 'Terlalu banyak permintaan saat ini. Silakan coba lagi nanti.';
  end if;

  select count(*) into v_cnt
    from appointments a join customers c on c.id = a.customer_id
   where c.phone = v_phone and a.type = 'booking'
     and a.status in ('pending', 'confirmed') and a.appointment_date >= v_today;
  if v_cnt >= 3 then
    raise exception 'Anda sudah memiliki 3 booking aktif. Selesaikan atau hubungi barbershop untuk mengubahnya.';
  end if;

  if exists (select 1 from appointments a
              where a.barber_id = v_brb and a.appointment_date = v_date and a.appointment_time = v_time
                and a.type = 'booking' and a.status not in ('cancelled', 'done', 'skipped')) then
    raise exception 'Maaf, jam tersebut baru saja dipesan. Silakan pilih jam lain.';
  end if;

  select id into v_cust from customers where phone = v_phone limit 1;
  if v_cust is null then
    v_cust := gen_id('CST');
    insert into customers(id, name, phone) values (v_cust, v_name, v_phone);
  end if;

  select coalesce(max(nullif(regexp_replace(queue_number, '[^0-9]', '', 'g'), '')::int), 0) + 1
    into v_next from appointments where appointment_date = v_date and type = 'booking';
  v_queue := 'B-' || lpad(v_next::text, 3, '0');

  insert into appointments(id, type, queue_number, customer_id, barber_id, service_id,
                           appointment_date, appointment_time, status, notes, source)
  values (gen_id('APT'), 'booking', v_queue, v_cust, v_brb, v_srv, v_date, v_time, 'pending', v_notes, 'website');

  insert into booking_rate_log(ip, phone) values (coalesce(v_ip, 'unknown'), v_phone);

  return jsonb_build_object('success', true, 'code', v_queue, 'date', v_date, 'time', v_time,
    'message', 'Booking berhasil dikirim. Barbershop akan mengonfirmasi lewat WhatsApp.');
end $function$;

-- 4) Booking manual oleh staf: jam wajib sesuai slot jadwal barber
create or replace function public.save_appointment(payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_id text := nullif(payload->>'id', '');
  v_type text; v_time text; v_date date; v_prefix text; v_next int; v_queue text;
  v_old appointments%rowtype; v_default text; w record;
begin
  perform app_assert(array['owner','manager','admin','barber']);
  perform require_any_module(array['booking','queue']);
  if coalesce(payload->>'customer_id', '') = '' or coalesce(payload->>'barber_id', '') = ''
     or coalesce(payload->>'service_id', '') = '' or coalesce(payload->>'appointment_date', '') = '' then
    raise exception 'Pelanggan, Barber, Layanan, dan Tanggal wajib diisi.';
  end if;

  perform pg_advisory_xact_lock(hashtext('bs_appointment'));
  v_type := coalesce(nullif(payload->>'type', ''), 'booking');
  perform require_module(case when v_type = 'walk_in' then 'queue' else 'booking' end);
  v_date := (payload->>'appointment_date')::date;
  v_time := coalesce(nullif(payload->>'appointment_time', ''), to_char(now() at time zone 'Asia/Jakarta', 'HH24:MI'));

  if v_id is not null then
    select * into v_old from appointments where id = v_id;
    if not found then raise exception 'Data jadwal tidak ditemukan.'; end if;
  end if;

  -- Jam booking harus jatuh tepat di slot jadwal barber (dicek untuk booking baru
  -- atau bila barber/tanggal/jam diubah, agar data lama tetap bisa disunting).
  if v_type = 'booking'
     and (v_id is null or v_old.barber_id is distinct from payload->>'barber_id'
          or v_old.appointment_date is distinct from v_date or v_old.appointment_time is distinct from v_time)
     and not barber_slot_aligned(payload->>'barber_id', v_date, v_time) then
    select * into w from barber_window(payload->>'barber_id', v_date);
    if not coalesce(w.working, false) or w.ws is null or w.we is null then
      raise exception 'Barber tidak bekerja pada tanggal tersebut.';
    end if;
    raise exception 'Jam % tidak sesuai slot jadwal barber. Pilih jam antara % - % dengan kelipatan % menit (mis. %).',
      v_time,
      lpad((w.ws / 60)::text, 2, '0') || ':' || lpad(mod(w.ws, 60)::text, 2, '0'),
      lpad((w.we / 60)::text, 2, '0') || ':' || lpad(mod(w.we, 60)::text, 2, '0'),
      barber_slot_step(payload->>'barber_id'),
      lpad((w.ws / 60)::text, 2, '0') || ':' || lpad(mod(w.ws, 60)::text, 2, '0');
  end if;

  if v_type = 'booking' and not barber_can_take(payload->>'barber_id', v_date, v_time,
           coalesce((select coalesce(booking_duration_minutes, duration_minutes) from services where id = payload->>'service_id'), 30), v_id) then
    raise exception 'Barber tidak tersedia pada tanggal/jam tersebut (di luar jadwal kerja, libur, slot penuh, atau bentrok dengan booking lain).';
  end if;

  if v_type = 'booking' then
    if exists (select 1 from appointments a
               where a.barber_id = payload->>'barber_id'
                 and a.appointment_date = v_date
                 and a.appointment_time = v_time
                 and a.status not in ('cancelled', 'done', 'skipped')
                 and (v_id is null or a.id <> v_id)) then
      raise exception 'Jadwal bentrok! Barber tersebut sudah memiliki jadwal pada tanggal & jam yang sama.';
    end if;
  end if;

  if v_id is not null then
    update appointments
       set type = v_type, customer_id = payload->>'customer_id', barber_id = payload->>'barber_id',
           service_id = payload->>'service_id', appointment_date = v_date, appointment_time = v_time,
           status = coalesce(nullif(payload->>'status', ''), v_old.status),
           notes = coalesce(payload->>'notes', '')
     where id = v_id;
    return jsonb_build_object('success', true, 'message', 'Jadwal berhasil diperbarui.');
  end if;

  v_prefix := case when v_type = 'walk_in' then 'A-' else 'B-' end;
  select coalesce(max(nullif(regexp_replace(queue_number, '[^0-9]', '', 'g'), '')::int), 0) + 1
    into v_next from appointments where appointment_date = v_date and type = v_type;
  v_queue := v_prefix || lpad(v_next::text, 3, '0');
  v_default := case when v_type = 'walk_in' then 'waiting' else 'confirmed' end;

  insert into appointments(id, type, queue_number, customer_id, barber_id, service_id,
                           appointment_date, appointment_time, status, notes)
  values (gen_id('APT'), v_type, v_queue, payload->>'customer_id', payload->>'barber_id', payload->>'service_id',
          v_date, v_time, coalesce(nullif(payload->>'status', ''), v_default), coalesce(payload->>'notes', ''));

  return jsonb_build_object('success', true,
    'message', (case when v_type = 'walk_in' then 'Antrean ' else 'Booking ' end) || v_queue || ' berhasil dibuat.');
end $function$;
