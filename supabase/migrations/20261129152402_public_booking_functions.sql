alter table appointments add column if not exists source text not null default 'staff';

create or replace function public_booking_options() returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  return jsonb_build_object(
    'today', today_wib(),
    'shop_name', coalesce((select value from shop_settings where key = 'shop_name'), 'BarberSync Pro'),
    'shop_phone', coalesce((select value from shop_settings where key = 'shop_phone'), ''),
    'open_time', coalesce(nullif((select value from shop_settings where key = 'booking_open_time'), ''), '09:00'),
    'close_time', coalesce(nullif((select value from shop_settings where key = 'booking_close_time'), ''), '21:00'),
    'slot_minutes', coalesce(nullif((select value from shop_settings where key = 'booking_slot_minutes'), '')::int, 30),
    'max_days', 30,
    'services', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', s.id, 'name', s.name, 'category', s.category,
        'duration_minutes', s.duration_minutes, 'price', s.price) order by s.category, s.name), '[]'::jsonb)
      from services s where s.is_active),
    'barbers', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', b.id, 'name', b.name, 'specialty', b.specialty) order by b.name), '[]'::jsonb)
      from barbers b where b.status <> 'off' and b.staff_role <> 'cashier')
  );
end $$;

create or replace function public_taken_slots(p_barber_id text, p_date text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_date date;
begin
  begin
    v_date := p_date::date;
  exception when others then
    return '[]'::jsonb;
  end;
  return (select coalesce(jsonb_agg(a.appointment_time), '[]'::jsonb)
            from appointments a
           where a.barber_id = p_barber_id
             and a.appointment_date = v_date
             and a.type = 'booking'
             and a.status not in ('cancelled', 'done', 'skipped'));
end $$;

create or replace function public_create_booking(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_name text := trim(coalesce(payload->>'name', ''));
  v_phone text := norm_phone(payload->>'phone');
  v_srv text := coalesce(payload->>'service_id', '');
  v_brb text := coalesce(payload->>'barber_id', '');
  v_time text := coalesce(payload->>'time', '');
  v_notes text := left(trim(coalesce(payload->>'notes', '')), 200);
  v_date date;
  v_today date := (now() at time zone 'Asia/Jakarta')::date;
  v_now_min int := extract(hour from (now() at time zone 'Asia/Jakarta'))::int * 60
                 + extract(minute from (now() at time zone 'Asia/Jakarta'))::int;
  v_open text := coalesce(nullif((select value from shop_settings where key = 'booking_open_time'), ''), '09:00');
  v_close text := coalesce(nullif((select value from shop_settings where key = 'booking_close_time'), ''), '21:00');
  v_slot int := coalesce(nullif((select value from shop_settings where key = 'booking_slot_minutes'), '')::int, 30);
  v_min int; v_omin int; v_cmin int;
  v_cust text; v_next int; v_queue text; v_cnt int; v_hour_ago text;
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
  v_omin := split_part(v_open, ':', 1)::int * 60 + split_part(v_open, ':', 2)::int;
  v_cmin := split_part(v_close, ':', 1)::int * 60 + split_part(v_close, ':', 2)::int;
  if v_min < v_omin or v_min >= v_cmin or mod(v_min - v_omin, greatest(v_slot, 5)) <> 0 then
    raise exception 'Jam booking di luar jam operasional.';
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

  perform pg_advisory_xact_lock(hashtext('bs_appointment'));

  v_hour_ago := to_char((now() - interval '1 hour') at time zone 'Asia/Jakarta', 'YYYY-MM-DD"T"HH24:MI:SS"+07:00"');
  select count(*) into v_cnt from appointments where source = 'website' and created_at >= v_hour_ago;
  if v_cnt >= 40 then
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

  return jsonb_build_object('success', true, 'code', v_queue, 'date', v_date, 'time', v_time,
    'message', 'Booking berhasil dikirim. Barbershop akan mengonfirmasi lewat WhatsApp.');
end $$;

revoke all on function public_booking_options(), public_taken_slots(text, text), public_create_booking(jsonb) from public;
grant execute on function public_booking_options(), public_taken_slots(text, text), public_create_booking(jsonb) to anon, authenticated;
