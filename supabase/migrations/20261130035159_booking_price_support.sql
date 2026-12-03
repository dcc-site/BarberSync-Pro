-- Harga khusus booking: kosong (null) = sama dengan harga biasa
alter table services add column if not exists booking_price numeric;
-- Harga yang dikunci saat booking dibuat (dipakai kasir saat pembayaran)
alter table appointments add column if not exists price numeric;

create or replace function appointments_set_price() returns trigger
language plpgsql security definer set search_path = public, pg_temp as $$
declare s services%rowtype;
begin
  if new.type = 'booking' then
    if tg_op = 'INSERT' or new.price is null
       or new.service_id is distinct from old.service_id or old.type is distinct from 'booking' then
      select * into s from services where id = new.service_id;
      if found then new.price := coalesce(s.booking_price, s.price); end if;
    end if;
  else
    new.price := null;  -- walk-in memakai harga normal di kasir
  end if;
  return new;
end $$;

drop trigger if exists trg_appointments_price on appointments;
create trigger trg_appointments_price
  before insert or update on appointments
  for each row execute function appointments_set_price();

revoke all on function appointments_set_price() from public, anon, authenticated;

-- save_service: tambah booking_price
create or replace function save_service(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id text := nullif(payload->>'id', '');
  v_dur int := coalesce(nullif(payload->>'duration_minutes', '')::numeric, 30);
  v_price numeric := coalesce(nullif(payload->>'price', '')::numeric, 0);
  v_bprice numeric := nullif(payload->>'booking_price', '')::numeric;
  v_active boolean := coalesce(payload->>'is_active', 'true') <> 'false';
begin
  perform app_assert(array['owner','manager']);
  if trim(coalesce(payload->>'name', '')) = '' then raise exception 'Nama layanan wajib diisi.'; end if;
  if v_dur <= 0 or v_price < 0 then raise exception 'Durasi harus lebih dari 0 dan harga tidak boleh negatif.'; end if;
  if v_bprice is not null and v_bprice < 0 then raise exception 'Harga booking tidak boleh negatif.'; end if;

  if v_id is not null then
    update services set name = trim(payload->>'name'), category = coalesce(nullif(payload->>'category', ''), 'Haircut'),
           duration_minutes = v_dur, price = v_price, booking_price = v_bprice, is_active = v_active
     where id = v_id;
    if not found then raise exception 'Layanan tidak ditemukan.'; end if;
    return jsonb_build_object('success', true, 'message', 'Layanan berhasil diperbarui.');
  end if;

  insert into services(id, name, category, duration_minutes, price, booking_price, is_active)
  values (gen_id('SRV'), trim(payload->>'name'), coalesce(nullif(payload->>'category', ''), 'Haircut'), v_dur, v_price, v_bprice, v_active);
  return jsonb_build_object('success', true, 'message', 'Layanan baru berhasil ditambahkan.');
end $$;

-- Halaman booking pelanggan: sertakan booking_price
do $do$
declare d text;
begin
  select pg_get_functiondef('public.public_booking_options()'::regprocedure) into d;
  if position('booking_price' in d) = 0 then
    if position($a$'duration_minutes', s.duration_minutes, 'price', s.price)$a$ in d) = 0 then
      raise exception 'Anchor public_booking_options tidak ditemukan';
    end if;
    d := replace(d, $a$'duration_minutes', s.duration_minutes, 'price', s.price)$a$,
                    $b$'duration_minutes', s.duration_minutes, 'price', s.price, 'booking_price', s.booking_price)$b$);
    execute d;
  end if;
end $do$;
