create or replace function save_appointment(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id text := nullif(payload->>'id', '');
  v_type text; v_time text; v_date date; v_prefix text; v_next int; v_queue text;
  v_old appointments%rowtype; v_default text;
begin
  perform app_assert(array['owner','manager','admin','barber']);
  if coalesce(payload->>'customer_id', '') = '' or coalesce(payload->>'barber_id', '') = ''
     or coalesce(payload->>'service_id', '') = '' or coalesce(payload->>'appointment_date', '') = '' then
    raise exception 'Pelanggan, Barber, Layanan, dan Tanggal wajib diisi.';
  end if;

  perform pg_advisory_xact_lock(hashtext('bs_appointment'));
  v_type := coalesce(nullif(payload->>'type', ''), 'booking');
  v_date := (payload->>'appointment_date')::date;
  v_time := coalesce(nullif(payload->>'appointment_time', ''), to_char(now() at time zone 'Asia/Jakarta', 'HH24:MI'));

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
    select * into v_old from appointments where id = v_id;
    if not found then raise exception 'Data jadwal tidak ditemukan.'; end if;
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
end $$;

create or replace function update_appointment_status(p_id text, p_status text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner','manager','admin','barber']);
  if p_status is null or p_status not in ('pending','confirmed','waiting','in_progress','done','cancelled','skipped') then
    raise exception 'Status jadwal tidak valid.';
  end if;
  update appointments set status = p_status where id = p_id;
  if not found then raise exception 'Data antrean/booking tidak ditemukan.'; end if;
  return jsonb_build_object('success', true, 'message', 'Status berhasil diubah menjadi ' || p_status);
end $$;

create or replace function delete_appointment(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner','manager','admin','barber']);
  delete from appointments where id = p_id;
  if not found then raise exception 'Data jadwal tidak ditemukan.'; end if;
  return jsonb_build_object('success', true, 'message', 'Data jadwal berhasil dihapus.');
end $$;

create or replace function save_customer(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_role text; v_id text := nullif(payload->>'id', ''); v_phone text; v_new text;
begin
  v_role := app_assert(array['owner','manager','admin','barber']);
  if trim(coalesce(payload->>'name', '')) = '' or trim(coalesce(payload->>'phone', '')) = '' then
    raise exception 'Nama pelanggan dan nomor WhatsApp wajib diisi.';
  end if;
  v_phone := norm_phone(payload->>'phone');

  if v_id is not null then
    update customers
       set name = trim(payload->>'name'), phone = v_phone,
           favorite_barber_id = coalesce(payload->>'favorite_barber_id', ''),
           hair_notes = coalesce(payload->>'hair_notes', '')
     where id = v_id;
    if not found then raise exception 'Pelanggan tidak ditemukan.'; end if;
    if (payload->>'loyalty_points') is not null and v_role in ('owner','manager') then
      update customers set loyalty_points = greatest(0, round(coalesce(nullif(payload->>'loyalty_points', '')::numeric, 0)))
       where id = v_id;
    end if;
    return jsonb_build_object('success', true, 'message', 'Data pelanggan berhasil diperbarui.');
  end if;

  v_new := gen_id('CST');
  insert into customers(id, name, phone, favorite_barber_id, hair_notes, total_visits, loyalty_points)
  values (v_new, trim(payload->>'name'), v_phone, coalesce(payload->>'favorite_barber_id', ''),
          coalesce(payload->>'hair_notes', ''), 0,
          greatest(0, round(coalesce(nullif(payload->>'loyalty_points', '')::numeric, 0))));
  return jsonb_build_object('success', true, 'id', v_new, 'message', 'Pelanggan baru berhasil ditambahkan.');
end $$;

create or replace function delete_customer(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner','manager']);
  delete from customers where id = p_id;
  if not found then raise exception 'Pelanggan tidak ditemukan.'; end if;
  return jsonb_build_object('success', true, 'message', 'Pelanggan berhasil dihapus.');
end $$;

create or replace function save_barber(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id text := nullif(payload->>'id', '');
  v_name text := trim(coalesce(payload->>'name', ''));
  v_uid uuid := nullif(payload->>'user_id', '')::uuid;
  v_ctype text := coalesce(nullif(payload->>'commission_type', ''), 'percent');
  v_comm numeric := coalesce(nullif(payload->>'commission_value', '')::numeric, 0);
  v_target numeric := coalesce(nullif(payload->>'bonus_target', '')::numeric, 0);
  v_bonus numeric := coalesce(nullif(payload->>'bonus_amount', '')::numeric, 0);
  v_btype text := case when payload->>'bonus_type' = 'percent' then 'percent' else 'fixed' end;
  v_base numeric := coalesce(nullif(payload->>'base_salary', '')::numeric, 0);
  v_prot numeric := coalesce(nullif(payload->>'salary_protection', '')::numeric, 0);
  v_status text := coalesce(nullif(payload->>'status', ''), 'available');
  v_staff text := case when payload->>'staff_role' in ('cashier','manager','barber') then payload->>'staff_role' else 'barber' end;
begin
  perform app_assert(array['owner','manager']);
  if v_name = '' then raise exception 'Nama Staff wajib diisi.'; end if;
  if v_base < 0 or v_prot < 0 or v_comm < 0 or v_target < 0 or v_bonus < 0 then
    raise exception 'Gaji pokok, proteksi gaji, komisi, dan bonus tidak boleh negatif.';
  end if;
  if v_ctype = 'percent' and v_comm > 100 then raise exception 'Persentase komisi tidak boleh melebihi 100%%.'; end if;
  if v_btype = 'percent' and v_bonus > 100 then raise exception 'Persentase bonus tidak boleh melebihi 100%%.'; end if;

  if v_id is not null then
    update barbers
       set user_id = v_uid, name = v_name, specialty = coalesce(payload->>'specialty', ''),
           commission_type = v_ctype, commission_value = v_comm, bonus_target = v_target,
           bonus_amount = v_bonus, status = v_status, bonus_type = v_btype,
           base_salary = v_base, salary_protection = v_prot, staff_role = v_staff
     where id = v_id;
    if not found then raise exception 'Data Staff tidak ditemukan.'; end if;
    return jsonb_build_object('success', true, 'message', 'Data Staff & akun login berhasil diperbarui.');
  end if;

  insert into barbers(id, user_id, name, specialty, commission_type, commission_value, bonus_target,
                      bonus_amount, status, bonus_type, base_salary, salary_protection, staff_role)
  values (gen_id('BRB'), v_uid, v_name, coalesce(payload->>'specialty', ''), v_ctype, v_comm, v_target,
          v_bonus, v_status, v_btype, v_base, v_prot, v_staff);
  return jsonb_build_object('success', true, 'message', 'Staff baru & akun login berhasil ditambahkan.');
end $$;

create or replace function update_barber_status(p_id text, p_status text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner','manager','admin','barber']);
  if p_status is null or p_status not in ('available','busy','off') then
    raise exception 'Status barber tidak valid.';
  end if;
  update barbers set status = p_status where id = p_id;
  if not found then raise exception 'Barber tidak ditemukan.'; end if;
  return jsonb_build_object('success', true, 'message', 'Status barber diperbarui.');
end $$;

create or replace function delete_barber(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner']);
  delete from barbers where id = p_id;
  if not found then raise exception 'Data Barber tidak ditemukan.'; end if;
  return jsonb_build_object('success', true, 'message', 'Data Barber berhasil dihapus.');
end $$;

create or replace function save_service(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id text := nullif(payload->>'id', '');
  v_dur int := coalesce(nullif(payload->>'duration_minutes', '')::numeric, 30);
  v_price numeric := coalesce(nullif(payload->>'price', '')::numeric, 0);
  v_active boolean := coalesce(payload->>'is_active', 'true') <> 'false';
begin
  perform app_assert(array['owner','manager']);
  if trim(coalesce(payload->>'name', '')) = '' then raise exception 'Nama layanan wajib diisi.'; end if;
  if v_dur <= 0 or v_price < 0 then raise exception 'Durasi harus lebih dari 0 dan harga tidak boleh negatif.'; end if;

  if v_id is not null then
    update services set name = trim(payload->>'name'), category = coalesce(nullif(payload->>'category', ''), 'Haircut'),
           duration_minutes = v_dur, price = v_price, is_active = v_active
     where id = v_id;
    if not found then raise exception 'Layanan tidak ditemukan.'; end if;
    return jsonb_build_object('success', true, 'message', 'Layanan berhasil diperbarui.');
  end if;

  insert into services(id, name, category, duration_minutes, price, is_active)
  values (gen_id('SRV'), trim(payload->>'name'), coalesce(nullif(payload->>'category', ''), 'Haircut'), v_dur, v_price, v_active);
  return jsonb_build_object('success', true, 'message', 'Layanan baru berhasil ditambahkan.');
end $$;

create or replace function delete_service(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform app_assert(array['owner']);
  delete from services where id = p_id;
  if not found then raise exception 'Layanan tidak ditemukan.'; end if;
  return jsonb_build_object('success', true, 'message', 'Layanan berhasil dihapus.');
end $$;
