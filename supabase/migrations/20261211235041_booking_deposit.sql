-- Uang muka (DP) booking online: Owner mengatur nominal/aktif, kasir/Owner mengonfirmasi DP secara manual,
-- DP dipotong dari tagihan di kasir, booking yang DP-nya tidak dibayar batal otomatis setelah batas waktu.

alter table appointments
  add column if not exists dp_amount numeric,
  add column if not exists dp_status text not null default 'none',
  add column if not exists dp_due_at timestamptz,
  add column if not exists dp_paid_at timestamptz,
  add column if not exists dp_method text,
  add column if not exists dp_by uuid,
  add column if not exists dp_cash_shift_id text,
  add column if not exists dp_refund_shift_id text,
  add column if not exists dp_refunded_at timestamptz;
alter table appointments drop constraint if exists appointments_dp_status_check;
alter table appointments add constraint appointments_dp_status_check
  check (dp_status in ('none', 'unpaid', 'paid', 'waived', 'used', 'forfeited', 'refunded'));

alter table transactions
  add column if not exists dp_amount numeric not null default 0,
  add column if not exists dp_appointment_id text,
  add column if not exists dp_shift_id text;

create or replace function public.shop_setting_num(p_key text, p_default numeric)
 returns numeric
 language sql
 stable security definer
 set search_path to 'public', 'pg_temp'
as $function$
  select coalesce((select case when trim(value) ~ '^[0-9]+(\.[0-9]+)?$' then trim(value)::numeric end
                     from shop_settings where key = p_key), p_default)
$function$;
alter function public.shop_setting_num(text, numeric) owner to barbersync_app;
revoke all on function public.shop_setting_num(text, numeric) from public, anon, authenticated;

create or replace function public.booking_dp_info()
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public', 'pg_temp'
as $function$
  select jsonb_build_object(
    'enabled', coalesce((select value from shop_settings where key = 'dp_enabled'), 'false') = 'true',
    'amount', shop_setting_num('dp_amount', 20000),
    'high_price', shop_setting_num('dp_high_price', 100000),
    'high_percent', least(shop_setting_num('dp_high_percent', 50), 100),
    'hold_minutes', greatest(shop_setting_num('dp_hold_minutes', 30), 5),
    'payment_info', coalesce((select value from shop_settings where key = 'dp_payment_info'), ''))
$function$;
alter function public.booking_dp_info() owner to barbersync_app;
revoke all on function public.booking_dp_info() from public, anon, authenticated;

-- Nominal DP untuk harga layanan tertentu (0 = tanpa DP).
create or replace function public.booking_dp_for(p_price numeric)
 returns numeric
 language plpgsql
 stable security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare d jsonb := booking_dp_info(); v numeric;
begin
  if not (d->>'enabled')::boolean or coalesce(p_price, 0) <= 0 then return 0; end if;
  if (d->>'high_price')::numeric > 0 and (d->>'high_percent')::numeric > 0 and p_price >= (d->>'high_price')::numeric then
    v := ceil(p_price * (d->>'high_percent')::numeric / 100 / 1000) * 1000;
  else
    v := (d->>'amount')::numeric;
  end if;
  return greatest(0, least(v, p_price));
end $function$;
alter function public.booking_dp_for(numeric) owner to barbersync_app;
revoke all on function public.booking_dp_for(numeric) from public, anon, authenticated;

-- Booking yang DP-nya tidak dibayar sampai batas waktu dibatalkan otomatis (dipanggil saat data dimuat/booking baru).
create or replace function public.expire_unpaid_dp()
 returns integer
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare n int;
begin
  update appointments
     set status = 'cancelled',
         notes = trim(both ' ' from notes || ' [Batal otomatis: DP tidak dibayar sampai batas waktu]')
   where type = 'booking' and dp_status = 'unpaid' and status = 'pending' and dp_due_at < now();
  get diagnostics n = row_count;
  return n;
end $function$;
alter function public.expire_unpaid_dp() owner to barbersync_app;
revoke all on function public.expire_unpaid_dp() from public, anon, authenticated;

-- Kasir/Owner mencatat DP: paid (diterima), waive (tanpa DP), forfeit (tidak datang, DP hangus), refund (dikembalikan).
create or replace function public.update_booking_dp(p_id text, p_action text, p_method text default '')
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  a appointments%rowtype;
  v_uid uuid := auth.uid();
  v_shift text;
  v_msg text;
begin
  perform app_assert(array['owner','manager','admin']);
  perform require_module('booking');
  select * into a from appointments where id = p_id and type = 'booking' for update;
  if not found then raise exception 'Data booking tidak ditemukan.'; end if;

  if p_action in ('paid', 'refund') and (p_action = 'paid' and p_method = 'Tunai' or p_action = 'refund' and a.dp_method = 'Tunai') then
    select sh.id into v_shift from barber_shifts sh join barbers b on b.id = sh.barber_id
     where b.user_id = v_uid and sh.closed_at is null order by sh.opened_at desc limit 1;
    if v_shift is null then
      raise exception 'Buka shift dulu: DP tunai % laci kas shift Anda.',
        case when p_action = 'paid' then 'masuk ke' else 'diambil dari' end;
    end if;
  end if;

  if p_action = 'paid' then
    if a.dp_status <> 'unpaid' then raise exception 'DP booking ini tidak sedang menunggu pembayaran.'; end if;
    if a.status in ('cancelled', 'done', 'skipped') then
      raise exception 'Booking ini sudah ditutup (%). Buat booking baru bila pelanggan tetap ingin datang.', a.status;
    end if;
    if coalesce(p_method, '') not in ('Transfer', 'QRIS', 'Tunai') then
      raise exception 'Pilih cara pembayaran DP: Transfer, QRIS, atau Tunai.';
    end if;
    update appointments
       set dp_status = 'paid', dp_paid_at = now(), dp_method = p_method, dp_by = v_uid, dp_cash_shift_id = v_shift,
           status = case when status = 'pending' then 'confirmed' else status end
     where id = a.id;
    v_msg := 'DP ' || a.queue_number || ' diterima (' || p_method || '). Booking terkonfirmasi.';
  elsif p_action = 'waive' then
    if a.dp_status <> 'unpaid' then raise exception 'DP booking ini tidak sedang menunggu pembayaran.'; end if;
    if a.status in ('cancelled', 'done', 'skipped') then raise exception 'Booking ini sudah ditutup.'; end if;
    update appointments
       set dp_status = 'waived', dp_by = v_uid,
           status = case when status = 'pending' then 'confirmed' else status end
     where id = a.id;
    v_msg := 'Booking ' || a.queue_number || ' dikonfirmasi tanpa DP.';
  elsif p_action = 'forfeit' then
    if a.dp_status <> 'paid' then raise exception 'Hanya DP yang sudah dibayar yang bisa dinyatakan hangus.'; end if;
    update appointments
       set dp_status = 'forfeited', dp_by = v_uid,
           status = case when status in ('cancelled', 'skipped') then status else 'skipped' end
     where id = a.id;
    v_msg := 'Booking ' || a.queue_number || ' ditandai tidak datang. DP hangus.';
  elsif p_action = 'refund' then
    if a.dp_status <> 'paid' then raise exception 'Hanya DP yang sudah dibayar yang bisa dikembalikan.'; end if;
    update appointments
       set dp_status = 'refunded', dp_refunded_at = now(), dp_refund_shift_id = v_shift, dp_by = v_uid,
           status = case when status in ('cancelled', 'skipped') then status else 'cancelled' end
     where id = a.id;
    v_msg := 'Booking ' || a.queue_number || ' dibatalkan. DP dikembalikan ke pelanggan.';
  else
    raise exception 'Aksi DP tidak valid.';
  end if;

  perform log_activity('BOOKING_DP', v_msg || ' Nominal ' || coalesce(a.dp_amount, 0));
  return jsonb_build_object('success', true, 'message', v_msg);
end $function$;
alter function public.update_booking_dp(text, text, text) owner to barbersync_app;
revoke all on function public.update_booking_dp(text, text, text) from public, anon;
grant execute on function public.update_booking_dp(text, text, text) to authenticated;

CREATE OR REPLACE FUNCTION public.public_booking_options()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  return jsonb_build_object(
    'today', today_wib(),
    'shop_name', coalesce((select value from shop_settings where key = 'shop_name'), 'BarberSync Pro'),
    'shop_phone', coalesce((select value from shop_settings where key = 'shop_phone'), ''),
    'open_time', coalesce(nullif((select value from shop_settings where key = 'booking_open_time'), ''), '09:00'),
    'close_time', coalesce(nullif((select value from shop_settings where key = 'booking_close_time'), ''), '21:00'),
    'slot_minutes', coalesce(nullif((select value from shop_settings where key = 'booking_slot_minutes'), '')::int, 30),
    'max_days', 30,
    'dp', booking_dp_info(),
    'booking_enabled', plan_has('booking') and coalesce(tenant_plan_status(app_tenant_id()), 'active') <> 'expired',
    'branches', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', br.id, 'name', br.name, 'address', br.address) order by br.name), '[]'::jsonb)
      from branches br where br.is_active),
    'services', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', s.id, 'name', s.name, 'category', s.category,
        'duration_minutes', s.duration_minutes, 'price', s.price, 'booking_price', s.booking_price, 'booking_duration_minutes', s.booking_duration_minutes) order by s.category, s.name), '[]'::jsonb)
      from services s where s.is_active),
    'barbers', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', b.id, 'name', b.name, 'specialty', b.specialty) order by b.name), '[]'::jsonb)
      from barbers b where b.status <> 'off' and b.staff_role <> 'cashier')
  );
end $function$;

CREATE OR REPLACE FUNCTION public.public_create_booking(payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
  v_branch text := nullif(payload->>'branch_id', ''); v_brb_branch text;
  v_dp numeric := 0; v_due timestamptz; v_dpi jsonb := booking_dp_info();
begin
  if coalesce(payload->>'website', '') <> '' then
    raise exception 'Permintaan tidak valid.';
  end if;
  if not plan_has('booking') or tenant_plan_status(app_tenant_id()) = 'expired' then
    raise exception 'Booking online belum tersedia untuk toko ini. Silakan hubungi barbershop langsung.';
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
  if not barber_booking_open(v_brb, v_date) then
    raise exception 'Barber belum membuka jadwal booking pada tanggal tersebut. Silakan pilih tanggal atau barber lain.';
  end if;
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

  if v_branch is not null and not exists (select 1 from branches where id = v_branch and is_active) then
    raise exception 'Cabang tidak tersedia.';
  end if;
  v_brb_branch := barber_branch_on(v_brb, v_date);
  if v_branch is not null and v_brb_branch is not null and v_brb_branch <> v_branch then
    raise exception 'Barber tidak bertugas di cabang ini pada tanggal tersebut. Silakan pilih barber lain.';
  end if;
  v_branch := coalesce(v_branch, v_brb_branch);

  if coalesce((barber_day_quota(v_brb, v_date)->>'quota')::int, 2147483647) <= (barber_day_quota(v_brb, v_date)->>'used')::int then
    raise exception 'Maaf, slot booking barber pada tanggal tersebut sudah penuh. Silakan pilih tanggal lain.';
  end if;

  if not barber_can_take(v_brb, v_date, v_time,
           coalesce((select coalesce(booking_duration_minutes, duration_minutes) from services where id = v_srv), 30)) then
    raise exception 'Jam tersebut tidak tersedia untuk durasi layanan ini. Silakan pilih jam lain.';
  end if;

  perform pg_advisory_xact_lock(hashtext('bs_appointment'));
  perform expire_unpaid_dp();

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

  select id into v_cust from customers where phone = v_phone order by (archived_at is not null) limit 1;
  update customers set archived_at = null where id = v_cust and archived_at is not null;
  if v_cust is null then
    v_cust := gen_id('CST');
    insert into customers(id, name, phone) values (v_cust, v_name, v_phone);
  end if;

  select coalesce(max(nullif(regexp_replace(queue_number, '[^0-9]', '', 'g'), '')::int), 0) + 1
    into v_next from appointments where appointment_date = v_date and type = 'booking';
  v_queue := 'B-' || lpad(v_next::text, 3, '0');

  v_dp := booking_dp_for((select coalesce(booking_price, price) from services where id = v_srv));
  if v_dp > 0 then
    v_due := now() + make_interval(mins => (v_dpi->>'hold_minutes')::int);
  end if;

  insert into appointments(id, type, queue_number, customer_id, barber_id, service_id,
                           appointment_date, appointment_time, status, notes, source, branch_id,
                           dp_amount, dp_status, dp_due_at)
  values (gen_id('APT'), 'booking', v_queue, v_cust, v_brb, v_srv, v_date, v_time, 'pending', v_notes, 'website', v_branch,
          nullif(v_dp, 0), case when v_dp > 0 then 'unpaid' else 'none' end, v_due);

  insert into booking_rate_log(ip, phone) values (coalesce(v_ip, 'unknown'), v_phone);

  if v_dp > 0 then
    return jsonb_build_object('success', true, 'code', v_queue, 'date', v_date, 'time', v_time,
      'dp_amount', v_dp, 'dp_due', to_char(v_due at time zone 'Asia/Jakarta', 'HH24:MI'),
      'dp_hold_minutes', (v_dpi->>'hold_minutes')::int, 'payment_info', v_dpi->>'payment_info',
      'message', 'Booking tercatat. Bayar DP agar jadwal Anda terkunci.');
  end if;
  return jsonb_build_object('success', true, 'code', v_queue, 'date', v_date, 'time', v_time,
    'message', 'Booking berhasil dikirim. Barbershop akan mengonfirmasi lewat WhatsApp.');
end $function$;

CREATE OR REPLACE FUNCTION public.barber_can_take(p_barber text, p_date date, p_time text, p_dur integer, p_exclude text DEFAULT NULL::text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
                and not (a.dp_status = 'unpaid' and a.dp_due_at < now())
                and v_start < to_min(a.appointment_time) + greatest(coalesce(a.duration_minutes, sv.duration_minutes, 30), 5)
                and v_end > to_min(a.appointment_time)) then
    return false;
  end if;
  return true;
end $function$;

CREATE OR REPLACE FUNCTION public.barber_day_quota(p_barber text, p_date date, p_exclude text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
     and (p_exclude is null or a.id <> p_exclude)
     and not (a.dp_status = 'unpaid' and a.dp_due_at < now());
  return jsonb_build_object('quota', v_q, 'used', v_used);
end $function$;

CREATE OR REPLACE FUNCTION public.create_transaction(payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_uid uuid := auth.uid();
  it jsonb;
  r record;
  prod products%rowtype;
  brb barbers%rowtype;
  cust customers%rowtype;
  v_qty numeric; v_price numeric; v_disc numeric; v_gross numeric;
  v_sub numeric := 0; v_order_disc numeric; v_total numeric;
  v_method text; v_cash numeric; v_change numeric;
  v_inv text; v_trx text; v_today text; v_count int;
  v_itemsub numeric; v_comm numeric; v_item_id text; v_items jsonb := '[]'::jsonb;
  v_new_stock int; v_now text := now_wib();
  v_per numeric; v_earn numeric; v_rate numeric;
  v_redeem_rp numeric; v_redeemed numeric; v_earned numeric;
  v_branch text;
  v_tip numeric := 0; v_tip_brb text; v_tip_shift text;
  v_tips jsonb := '[]'::jsonb; tp jsonb; v_tp_amt numeric;
  v_my_shift text; v_first_brb text; v_item_shift text; v_net numeric; v_alloc numeric := 0; v_n int; v_i int := 0;
  v_gross_item numeric; v_net_item numeric; v_comm_full numeric; v_comm_disc numeric; v_min_comm numeric;
  v_dp numeric := 0; v_apt appointments%rowtype; v_dp_shift text;
begin
  perform app_assert(array['owner','manager','admin','barber']);
  perform require_module('pos');

  if payload is null or jsonb_typeof(payload->'items') is distinct from 'array'
     or jsonb_array_length(payload->'items') = 0 then
    raise exception 'Keranjang belanja masih kosong.';
  end if;

  perform pg_advisory_xact_lock(hashtext('bs_create_transaction:' || coalesce(current_tenant_id(), default_tenant_id())));
  if not exists (select 1 from barbers where user_id = v_uid) then
    raise exception 'Akun Anda belum terdaftar sebagai staf. Daftarkan akun Anda di menu Data Barber (misalnya sebagai Kasir), lalu buka shift sebelum memproses pembayaran.';
  end if;
  select sh.id into v_my_shift from barber_shifts sh join barbers b on b.id = sh.barber_id
   where b.user_id = v_uid and sh.closed_at is null order by sh.opened_at desc limit 1;
  if v_my_shift is null then
    raise exception 'Anda belum buka shift. Buka shift dan isi modal awal laci kas sebelum memproses pembayaran.';
  end if;
  if (select role from profiles where id = v_uid) = 'owner' then
    v_branch := nullif(payload->>'branch_id', '');
  else
    v_branch := coalesce((select sh_b.branch_id from barber_shifts sh_b where sh_b.id = v_my_shift), my_work_branch());
    if v_branch is null and exists (select 1 from branches where is_active) then
      raise exception 'Akun Anda belum ditugaskan ke cabang. Hubungi Owner untuk mengatur penugasan cabang sebelum membuat transaksi.';
    end if;
  end if;
  if v_branch is not null and not exists (select 1 from branches where id = v_branch and is_active) then
    raise exception 'Cabang tidak ditemukan atau tidak aktif.';
  end if;

  for it in select value from jsonb_array_elements(payload->'items') loop
    v_qty := nullif(it->>'qty', '')::numeric;
    v_price := nullif(it->>'unit_price', '')::numeric;
    v_disc := coalesce(nullif(it->>'discount', '')::numeric, 0);

    if v_qty is null or v_qty <= 0 then
      raise exception 'Jumlah item "%" harus lebih dari 0.', it->>'item_name';
    end if;
    if v_price is null or v_price < 0 then
      raise exception 'Harga item "%" tidak valid.', it->>'item_name';
    end if;
    if v_disc < 0 then
      raise exception 'Diskon item "%" tidak boleh negatif.', it->>'item_name';
    end if;
    v_gross := v_price * v_qty;
    if v_disc > v_gross then
      raise exception 'Diskon item "%" tidak boleh melebihi harga item.', it->>'item_name';
    end if;

    if it->>'item_type' = 'service' then
      if coalesce(it->>'barber_id', '') = '' or not exists (select 1 from barbers where id = it->>'barber_id') then
        raise exception 'Wajib memilih Barber yang melayani untuk layanan "%".', it->>'item_name';
      end if;
      if open_shift_id(it->>'barber_id') is null then
        raise exception '% belum buka shift (atau shift-nya sudah ditutup). Buka shift dulu sebelum mencatat layanan "%".',
          (select name from barbers where id = it->>'barber_id'), it->>'item_name';
      end if;
      if v_first_brb is null then v_first_brb := it->>'barber_id'; end if;
    elsif it->>'item_type' = 'product' then
      if not exists (select 1 from products where id = it->>'item_id') then
        raise exception 'Produk "%" tidak ditemukan di database.', it->>'item_name';
      end if;
    else
      raise exception 'Tipe item tidak dikenali.';
    end if;

    v_sub := v_sub + (v_gross - v_disc);
  end loop;

  for r in
    select i.value->>'item_id' as pid, sum((i.value->>'qty')::numeric) as q
    from jsonb_array_elements(payload->'items') i
    where i.value->>'item_type' = 'product'
    group by 1
  loop
    select * into prod from products where id = r.pid for update;
    if r.q > prod.stock then
      raise exception 'Stok produk "%" tidak mencukupi (tersisa %).', prod.name, prod.stock;
    end if;
  end loop;

  v_order_disc := coalesce(nullif(payload->>'discount_total', '')::numeric, 0);
  if v_order_disc < 0 then raise exception 'Diskon total tidak boleh negatif.'; end if;
  if v_order_disc > v_sub then raise exception 'Diskon total tidak boleh melebihi subtotal transaksi.'; end if;
  v_total := v_sub - v_order_disc;

  if jsonb_typeof(payload->'tips') = 'array' and jsonb_array_length(payload->'tips') > 0 then
    for tp in select value from jsonb_array_elements(payload->'tips') loop
      begin
        v_tp_amt := coalesce(nullif(trim(coalesce(tp->>'amount', '')), '')::numeric, 0);
      exception when others then raise exception 'Nominal tip tidak valid.';
      end;
      if v_tp_amt < 0 then raise exception 'Nominal tip tidak boleh negatif.'; end if;
      if v_tp_amt > 0 then
        v_tips := v_tips || jsonb_build_array(jsonb_build_object('barber_id', coalesce(tp->>'barber_id', ''), 'amount', round(v_tp_amt)));
      end if;
    end loop;
  else
    begin
      v_tip := coalesce(nullif(trim(coalesce(payload->>'tip_amount', '')), '')::numeric, 0);
    exception when others then raise exception 'Nominal tip tidak valid.';
    end;
    if v_tip < 0 then raise exception 'Nominal tip tidak boleh negatif.'; end if;
    if v_tip > 0 then
      v_tips := jsonb_build_array(jsonb_build_object('barber_id', coalesce(nullif(payload->>'tip_barber_id', ''), v_first_brb, ''), 'amount', v_tip));
    end if;
  end if;
  v_tip := 0;
  for tp in select value from jsonb_array_elements(v_tips) loop
    if tp->>'barber_id' = '' then
      raise exception 'Tip hanya bisa dicatat untuk transaksi yang berisi layanan barber.';
    end if;
    if not exists (select 1 from jsonb_array_elements(payload->'items') i
                    where i.value->>'item_type' = 'service' and i.value->>'barber_id' = tp->>'barber_id') then
      raise exception 'Penerima tip harus barber yang melayani di transaksi ini.';
    end if;
    v_tip := v_tip + (tp->>'amount')::numeric;
  end loop;
  if (select count(distinct x->>'barber_id') from jsonb_array_elements(v_tips) x) < jsonb_array_length(v_tips) then
    raise exception 'Satu barber hanya boleh menerima satu tip per transaksi.';
  end if;
  select coalesce(jsonb_agg(x || jsonb_build_object('shift_id', open_shift_id(x->>'barber_id'))), '[]'::jsonb)
    into v_tips from jsonb_array_elements(v_tips) x;
  if jsonb_array_length(v_tips) > 0 then
    v_tip_brb := v_tips->0->>'barber_id';
    v_tip_shift := v_tips->0->>'shift_id';
  end if;

  -- DP booking yang sudah dibayar dipotong dari tagihan (pendapatan tetap dihitung penuh)
  if coalesce(payload->>'appointment_id', '') <> '' then
    select * into v_apt from appointments where id = payload->>'appointment_id' for update;
    if found and v_apt.dp_status = 'paid' then
      v_dp := least(coalesce(v_apt.dp_amount, 0), v_total);
    end if;
  end if;

  v_method := coalesce(nullif(payload->>'payment_method', ''), 'Tunai');
  if v_method = 'Tunai' then
    v_cash := coalesce(nullif(payload->>'cash_received', '')::numeric, 0);
    if v_cash < v_total + v_tip - v_dp then
      raise exception 'Nominal uang tunai diterima kurang dari total tagihan%.', case when v_tip > 0 then ' + tip' else '' end ||
        case when v_dp > 0 then ' (setelah dipotong DP)' else '' end;
    end if;
    v_change := v_cash - v_total - v_tip + v_dp;
  else
    v_cash := v_total + v_tip - v_dp;
    v_change := 0;
  end if;

  v_today := to_char(now() at time zone 'Asia/Jakarta', 'YYYYMMDD');
  select coalesce(max(substr(invoice_no, 14)::int), 0) into v_count from transactions
   where tenant_id = coalesce(current_tenant_id(), default_tenant_id()) and invoice_no ~ ('^INV-' || v_today || '-[0-9]{1,9}$');
  v_inv := 'INV-' || v_today || '-' || lpad((v_count + 1)::text, greatest(4, length((v_count + 1)::text)), '0');
  v_trx := gen_id('TRX');

  insert into transactions(id, invoice_no, customer_id, cashier_id, subtotal, discount_total, total,
                           payment_method, cash_received, change_amount, status, created_at, branch_id, shift_id,
                           tip_amount, tip_barber_id, tip_shift_id, tips, dp_amount, dp_appointment_id)
  values (v_trx, v_inv, coalesce(payload->>'customer_id', ''), v_uid, v_sub, v_order_disc, v_total,
          v_method, v_cash, v_change, 'paid', v_now, v_branch, v_my_shift,
          v_tip, v_tip_brb, v_tip_shift, v_tips, v_dp, case when v_dp > 0 then v_apt.id end);
  v_n := jsonb_array_length(payload->'items');

  for it in select value from jsonb_array_elements(payload->'items') loop
    v_qty := (it->>'qty')::numeric;
    v_price := (it->>'unit_price')::numeric;
    v_disc := coalesce(nullif(it->>'discount', '')::numeric, 0);
    v_itemsub := v_price * v_qty - v_disc;
    v_comm := 0;

    if it->>'item_type' = 'service' then
      select * into brb from barbers where id = it->>'barber_id';
      -- harga bersih layanan: setelah diskon item dan bagian proporsional diskon total / tukar poin
      v_gross_item := v_price * v_qty;
      v_net_item := v_itemsub - case when v_sub > 0 then v_order_disc * v_itemsub / v_sub else 0 end;
      if v_net_item < 0 then v_net_item := 0; end if;
      if brb.commission_type = 'percent' then
        v_comm_full := round(v_gross_item * brb.commission_value / 100);
        v_comm_disc := round(v_net_item * brb.commission_value / 100);
      else
        v_comm_full := brb.commission_value * v_qty;
        v_comm_disc := case when v_gross_item > 0 then round(brb.commission_value * v_qty * v_net_item / v_gross_item) else v_comm_full end;
      end if;
      if v_comm_disc < v_comm_full then
        -- ada diskon: komisi minimal Rp10.000 per layanan, tapi tidak melebihi komisi tanpa diskon
        v_min_comm := coalesce(nullif((select value from shop_settings where key = 'commission_min_per_service'), '')::numeric, 10000) * v_qty;
        v_comm := greatest(v_comm_disc, least(v_min_comm, v_comm_full));
      else
        v_comm := v_comm_full;
      end if;
    end if;

    v_i := v_i + 1;
    if v_i = v_n then
      v_net := v_total - v_alloc;
    else
      v_net := round(v_itemsub - case when v_sub > 0 then v_order_disc * v_itemsub / v_sub else 0 end);
      v_alloc := v_alloc + v_net;
    end if;
    v_item_shift := case when it->>'item_type' = 'service' then open_shift_id(it->>'barber_id')
                         else coalesce(open_shift_id(v_first_brb), v_my_shift) end;
    v_item_id := gen_id('TRXI');
    insert into transaction_items(id, transaction_id, item_type, item_id, item_name, barber_id,
                                  qty, unit_price, discount, subtotal, commission_amount, shift_id, net_amount)
    values (v_item_id, v_trx, it->>'item_type', coalesce(it->>'item_id', ''), coalesce(it->>'item_name', ''),
            coalesce(it->>'barber_id', ''), v_qty, v_price, v_disc, v_itemsub, v_comm, v_item_shift, v_net);

    v_items := v_items || jsonb_build_object(
      'id', v_item_id, 'transaction_id', v_trx, 'item_type', it->>'item_type',
      'item_id', it->>'item_id', 'item_name', it->>'item_name',
      'barber_id', coalesce(it->>'barber_id', ''), 'qty', v_qty, 'unit_price', v_price,
      'discount', v_disc, 'subtotal', v_itemsub, 'commission_amount', v_comm);

    if it->>'item_type' = 'product' then
      update products set stock = stock - v_qty where id = it->>'item_id' returning stock into v_new_stock;
      insert into stock_logs(id, product_id, change_type, qty_change, stock_after, reference_id, notes, created_at)
      values (gen_id('STK'), it->>'item_id', 'sale', -v_qty, v_new_stock, v_inv,
              'Penjualan POS (' || v_inv || ')', v_now);
    end if;
  end loop;

  if coalesce(payload->>'customer_id', '') <> '' then
    select * into cust from customers where id = payload->>'customer_id' for update;
    if found then
      v_per  := coalesce(nullif((select value from shop_settings where key = 'loyalty_points_per_amount'), '')::numeric, 10000);
      v_earn := coalesce(nullif((select value from shop_settings where key = 'loyalty_points_earned'), '')::numeric, 10);
      v_rate := coalesce(nullif((select value from shop_settings where key = 'loyalty_redemption_rate'), '')::numeric, 1000);
      v_redeem_rp := coalesce(nullif(payload->>'redeem_points_rp', '')::numeric, 0);
      if not plan_has('loyalty') then
        if v_redeem_rp > 0 then perform plan_assert('loyalty'); end if;
        v_earn := 0;
      end if;
      v_redeemed := case when v_redeem_rp > 0 and v_rate > 0 then round(v_redeem_rp / v_rate) else 0 end;
      v_earned := case when v_per > 0 then floor(v_total / v_per) * v_earn else 0 end;
      if v_redeemed > cust.loyalty_points then
        raise exception 'Poin pelanggan tidak mencukupi untuk penukaran.';
      end if;
      update customers
         set total_visits = total_visits + 1,
             loyalty_points = greatest(0, loyalty_points - v_redeemed + v_earned)
       where id = cust.id;
    end if;
  end if;

  if coalesce(payload->>'appointment_id', '') <> '' then
    update appointments set status = 'done' where id = payload->>'appointment_id';
  end if;
  if v_dp > 0 then
    -- DP mengurangi uang tunai yang masuk ke laci shift barber yang melayani booking ini
    select ti.shift_id into v_dp_shift from transaction_items ti
     where ti.transaction_id = v_trx and ti.item_type = 'service' and ti.shift_id is not null
     order by (ti.barber_id = v_apt.barber_id) desc, ti.id limit 1;
    update transactions set dp_shift_id = coalesce(v_dp_shift, v_my_shift) where id = v_trx;
    update appointments set dp_status = 'used' where id = v_apt.id;
  end if;

  perform log_activity('CREATE_TRANSACTION', 'Membuat transaksi ' || v_inv || ' senilai ' || v_total ||
      case when v_tip > 0 then ' (tip ' || v_tip || ')' else '' end);

  return jsonb_build_object(
    'transaction', jsonb_build_object(
      'id', v_trx, 'invoice_no', v_inv, 'customer_id', coalesce(payload->>'customer_id', ''),
      'cashier_id', v_uid, 'subtotal', v_sub, 'discount_total', v_order_disc, 'total', v_total,
      'payment_method', v_method, 'cash_received', v_cash, 'change_amount', v_change,
      'status', 'paid', 'created_at', v_now, 'branch_id', v_branch,
      'tip_amount', v_tip, 'tip_barber_id', v_tip_brb, 'tips', v_tips,
      'dp_amount', v_dp, 'dp_appointment_id', case when v_dp > 0 then v_apt.id end),
    'items', v_items);
end $function$;

CREATE OR REPLACE FUNCTION public.void_transaction(p_id text, p_reason text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare t transactions%rowtype; it record; v_new int; v_now text := now_wib();
begin
  perform app_assert(array['owner','manager']);
  perform pg_advisory_xact_lock(hashtext('bs_void'));
  select * into t from transactions where id = p_id for update;
  if not found then raise exception 'Data transaksi tidak ditemukan.'; end if;
  if t.status = 'void' then raise exception 'Transaksi ini sudah dibatalkan (void) sebelumnya.'; end if;

  update transactions set status = 'void' where id = p_id;
  if t.dp_amount > 0 and t.dp_appointment_id is not null then
    update appointments set dp_status = 'paid' where id = t.dp_appointment_id and dp_status = 'used';
  end if;

  for it in select * from transaction_items where transaction_id = p_id and item_type = 'product' loop
    update products set stock = stock + it.qty where id = it.item_id returning stock into v_new;
    if found then
      insert into stock_logs(id, product_id, change_type, qty_change, stock_after, reference_id, notes, created_at)
      values (gen_id('STK'), it.item_id, 'void_return', it.qty, v_new, t.invoice_no,
              'Void transaksi ' || t.invoice_no || case when coalesce(p_reason, '') <> '' then ': ' || p_reason else '' end,
              v_now);
    end if;
  end loop;

  perform log_activity('VOID_TRANSACTION', 'Membatalkan transaksi ' || t.invoice_no ||
                       case when coalesce(p_reason, '') <> '' then ': ' || p_reason else '' end);
  return jsonb_build_object('success', true, 'message', 'Transaksi ' || t.invoice_no || ' berhasil dibatalkan (void).');
end $function$;

CREATE OR REPLACE FUNCTION public.shift_cash_summary(p_shift text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  with it as (
    select ti.*, t.payment_method, t.id trx
      from transaction_items ti join transactions t on t.id = ti.transaction_id
     where ti.shift_id = p_shift and t.status = 'paid'
  )
  select jsonb_build_object(
    'trx_count', (select count(distinct trx) from it),
    'total', (select coalesce(sum(net_amount), 0) from it),
    'cash_sales', (select coalesce(sum(net_amount), 0) from it where payment_method = 'Tunai')
                  - (select coalesce(sum(t.dp_amount), 0) from transactions t
                      where t.dp_shift_id = p_shift and t.status = 'paid' and t.payment_method = 'Tunai')
                  + (select coalesce(sum(a.dp_amount), 0) from appointments a
                      where a.dp_cash_shift_id = p_shift and a.dp_method = 'Tunai')
                  - (select coalesce(sum(a.dp_amount), 0) from appointments a
                      where a.dp_refund_shift_id = p_shift and a.dp_method = 'Tunai'),
    'dp_cash_in', (select coalesce(sum(a.dp_amount), 0) from appointments a
                    where a.dp_cash_shift_id = p_shift and a.dp_method = 'Tunai'),
    'dp_used', (select coalesce(sum(t.dp_amount), 0) from transactions t where t.dp_shift_id = p_shift and t.status = 'paid'),
    'commission', (select coalesce(sum(commission_amount), 0) from it),
    'by_method', (select coalesce(jsonb_agg(jsonb_build_object('method', m, 'count', c, 'amount', a) order by a desc), '[]'::jsonb)
                    from (select payment_method m, count(distinct trx) c, sum(net_amount) a from it group by 1) x),
    'services', (select coalesce(jsonb_agg(jsonb_build_object('name', n, 'qty', q, 'amount', a) order by a desc), '[]'::jsonb)
                   from (select item_name n, sum(qty) q, sum(net_amount) a from it where item_type = 'service' group by 1) x),
    'products', (select coalesce(jsonb_agg(jsonb_build_object('name', n, 'qty', q, 'amount', a) order by a desc), '[]'::jsonb)
                   from (select item_name n, sum(qty) q, sum(net_amount) a from it where item_type = 'product' group by 1) x)
  ) || shift_tip_summary(p_shift)
$function$;

CREATE OR REPLACE FUNCTION public.get_all_app_data()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_role text;
  v_uid uuid := auth.uid();
  v_priv boolean;
  v_my_barber text;
  v_branch text;
  v_home text;
begin
  v_role := app_assert(null);
  perform expire_unpaid_dp();
  v_priv := v_role in ('owner', 'manager');
  select id into v_my_barber from barbers where user_id = v_uid limit 1;
  v_branch := my_work_branch();
  v_home := my_branch();

  return jsonb_build_object(
    'serverDate', today_wib(),
    'myBranchId', v_branch,
    'homeBranchId', v_home,
    'users', case when v_priv then
      (select coalesce(jsonb_agg(jsonb_build_object(
          'id', u.id, 'name', u.name, 'email', u.email, 'role', u.role,
          'status', u.status, 'created_at', u.created_at, 'initial_password', ''
        ) order by u.created_at), '[]'::jsonb) from profiles u)
      else '[]'::jsonb end,
    'barbers', (select coalesce(jsonb_agg(
        case when v_priv or b.user_id = v_uid then to_jsonb(b)
             else to_jsonb(b) - array['base_salary','salary_protection','bonus_target','bonus_amount','bonus_type','commission_type','commission_value']
        end order by b.id), '[]'::jsonb) from barbers b where b.archived_at is null),
    'archivedBarbers', (select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'name', b.name, 'staff_role', b.staff_role,
        'branch_id', b.branch_id, 'archived_at', b.archived_at) order by b.id), '[]'::jsonb)
      from barbers b where b.archived_at is not null),
    'customers', (select coalesce(jsonb_agg(to_jsonb(c) order by c.created_at), '[]'::jsonb) from customers c where c.archived_at is null),
    'plan', tenant_plan_info(),
    'archivedCustomers', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'phone', c.phone,
        'archived_at', c.archived_at) order by c.created_at), '[]'::jsonb)
      from customers c where c.archived_at is not null),
    'services', (select coalesce(jsonb_agg(to_jsonb(s) order by s.id), '[]'::jsonb) from services s),
    'products', (select coalesce(jsonb_agg(to_jsonb(p) order by p.id), '[]'::jsonb) from products p),
    'appointments', (select coalesce(jsonb_agg(to_jsonb(a) order by a.appointment_date, a.appointment_time), '[]'::jsonb) from appointments a),
    'transactions', (select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at), '[]'::jsonb)
        from transactions t
        where (v_branch is null or v_role = 'barber' or t.branch_id = v_branch or t.cashier_id = v_uid
               or exists (select 1 from transaction_items ix where ix.transaction_id = t.id and ix.barber_id = v_my_barber))
          and (v_role <> 'barber'
           or t.cashier_id = v_uid
           or exists (select 1 from transaction_items i where i.transaction_id = t.id and i.barber_id = v_my_barber))),
    'transactionItems', (select coalesce(jsonb_agg(to_jsonb(i) order by i.id), '[]'::jsonb)
        from transaction_items i
        where (v_branch is null or v_role = 'barber' or exists (select 1 from transactions tt where tt.id = i.transaction_id
               and (tt.branch_id = v_branch or tt.cashier_id = v_uid
                    or exists (select 1 from transaction_items ix where ix.transaction_id = tt.id and ix.barber_id = v_my_barber)))) and (v_role <> 'barber' or i.barber_id = v_my_barber)),
    'stockLogs', (select coalesce(jsonb_agg(to_jsonb(l) order by l.created_at), '[]'::jsonb)
        from stock_logs l where v_role <> 'barber'),
    'commissionPayouts', (select coalesce(jsonb_agg(to_jsonb(cp) order by cp.id), '[]'::jsonb)
        from commission_payouts cp where (v_home is null or cp.branch_id = v_home or cp.barber_id = v_my_barber) and (v_role <> 'barber' or cp.barber_id = v_my_barber)),
    'expenses', case when v_priv then
        (select coalesce(jsonb_agg(to_jsonb(e) order by e.expense_date, e.created_at), '[]'::jsonb) from expenses e where v_branch is null or e.branch_id = v_branch)
        else '[]'::jsonb end,
    'branches', (select coalesce(jsonb_agg(to_jsonb(br) order by br.id), '[]'::jsonb) from branches br),
    'permissions', (select coalesce(jsonb_agg(to_jsonb(pm)), '[]'::jsonb) from permissions pm),
    'activityLogs', case when v_role in ('owner','manager','admin') then
        (select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]'::jsonb)
           from (select * from activity_logs order by created_at desc limit 50) x)
        else '[]'::jsonb end,
    'barberSchedules', (select coalesce(jsonb_agg(to_jsonb(bs) order by bs.barber_id, bs.weekday), '[]'::jsonb) from barber_schedules bs),
    'userPermissions', (select coalesce(jsonb_agg(to_jsonb(up)), '[]'::jsonb) from user_permissions up where v_role = 'owner' or up.user_id = v_uid),
    'barberSlotDays', (select coalesce(jsonb_agg(to_jsonb(bd) order by bd.slot_date, bd.barber_id), '[]'::jsonb) from barber_slot_days bd where bd.slot_date >= (now() at time zone 'Asia/Jakarta')::date),
    'barberTimeOff', (select coalesce(jsonb_agg(to_jsonb(bt) order by bt.off_date, bt.start_time), '[]'::jsonb) from barber_time_off bt where bt.off_date >= (now() at time zone 'Asia/Jakarta')::date),
    'barberShifts', (select coalesce(jsonb_agg(to_jsonb(sh) - array['open_lat','open_lng','open_acc','close_lat','close_lng','close_acc']
          || case when v_priv then jsonb_build_object('open_lat', sh.open_lat, 'open_lng', sh.open_lng, 'open_acc', sh.open_acc,
                                                       'close_lat', sh.close_lat, 'close_lng', sh.close_lng, 'close_acc', sh.close_acc)
                  else '{}'::jsonb end
          order by sh.opened_at), '[]'::jsonb)
        from barber_shifts sh
        where sh.shift_date >= (now() at time zone 'Asia/Jakarta')::date - 62
          and (v_priv and (v_branch is null or sh.branch_id = v_branch) or sh.barber_id = v_my_barber)),
    'settings', (select coalesce(jsonb_object_agg(ss.key, ss.value), '{}'::jsonb) from shop_settings ss)
  );
end $function$;
