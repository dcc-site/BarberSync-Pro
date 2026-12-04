-- Penempatan cabang per hari pada jadwal kerja barber.
-- * barber_schedules.branch_id: cabang tempat barber bertugas pada hari itu
--   (kosong = ikut cabang penempatan di Data Barber).
-- * barber_branch_on(barber, tanggal): cabang efektif barber pada tanggal tertentu.
-- * Buka shift, transaksi POS, dan booking mengikuti cabang hari itu.
-- * Booking online: pelanggan memilih cabang, lalu tanggal, lalu barber yang bertugas di sana.

alter table barber_schedules add column if not exists branch_id text references branches(id) on delete set null;
alter table appointments     add column if not exists branch_id text references branches(id) on delete set null;
create index if not exists idx_appt_branch_date on appointments(branch_id, appointment_date);

-- Cabang efektif barber pada tanggal tertentu:
-- cabang di jadwal mingguan hari itu, jika kosong cabang penempatan barber (null = semua cabang).
create or replace function barber_branch_on(p_barber text, p_date date) returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(
    (select s.branch_id from barber_schedules s
      where s.barber_id = p_barber and s.weekday = extract(dow from p_date)::int),
    (select b.branch_id from barbers b where b.id = p_barber))
$$;
revoke all on function barber_branch_on(text, date) from public, anon, authenticated;

-- Booking/antrean otomatis tercatat di cabang barber pada tanggal tersebut.
create or replace function appointments_set_branch() returns trigger
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if tg_op = 'INSERT' then
    new.branch_id := coalesce(new.branch_id, barber_branch_on(new.barber_id, new.appointment_date));
  elsif new.barber_id is distinct from old.barber_id or new.appointment_date is distinct from old.appointment_date then
    new.branch_id := coalesce(barber_branch_on(new.barber_id, new.appointment_date), new.branch_id);
  end if;
  return new;
end $$;
revoke all on function appointments_set_branch() from public, anon, authenticated;
drop trigger if exists trg_appointments_branch on appointments;
create trigger trg_appointments_branch before insert or update on appointments
  for each row execute function appointments_set_branch();

update appointments a set branch_id = b.branch_id
  from barbers b where b.id = a.barber_id and a.branch_id is null and b.branch_id is not null;

-- save_barber_schedule: cabang per hari (hanya Owner yang boleh mengubah penempatan cabang)
do $do$ declare d text;
begin
  select pg_get_functiondef('public.save_barber_schedule(jsonb)'::regprocedure) into d;
  if position('v_brc' in d) > 0 then return; end if;
  if position(E'v_wd int; v_work boolean; v_s text; v_e text; v_max int;' in d) = 0
     or position($a$    insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, max_bookings)
    values (v_barber, v_wd, v_work, v_s, v_e, v_max)
    on conflict (barber_id, weekday) do update
      set is_working = excluded.is_working, start_time = excluded.start_time,
          end_time = excluded.end_time, max_bookings = excluded.max_bookings;$a$ in d) = 0 then
    raise exception 'Anchor save_barber_schedule';
  end if;
  d := replace(d, E'v_wd int; v_work boolean; v_s text; v_e text; v_max int;',
                  E'v_wd int; v_work boolean; v_s text; v_e text; v_max int; v_brc text; v_set_brc boolean;');
  d := replace(d, $a$    insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, max_bookings)
    values (v_barber, v_wd, v_work, v_s, v_e, v_max)
    on conflict (barber_id, weekday) do update
      set is_working = excluded.is_working, start_time = excluded.start_time,
          end_time = excluded.end_time, max_bookings = excluded.max_bookings;$a$,
    $b$    v_set_brc := v_role = 'owner' and d ? 'branch_id';
    v_brc := nullif(d->>'branch_id', '');
    if v_set_brc and v_brc is not null and not exists (select 1 from branches where id = v_brc and is_active) then
      raise exception 'Cabang untuk hari % tidak ditemukan atau tidak aktif.', v_wd;
    end if;
    insert into barber_schedules(barber_id, weekday, is_working, start_time, end_time, max_bookings, branch_id)
    values (v_barber, v_wd, v_work, v_s, v_e, v_max, case when v_set_brc then v_brc end)
    on conflict (barber_id, weekday) do update
      set is_working = excluded.is_working, start_time = excluded.start_time,
          end_time = excluded.end_time, max_bookings = excluded.max_bookings,
          branch_id = case when v_set_brc then excluded.branch_id else barber_schedules.branch_id end;$b$);
  execute d;
end $do$;

-- shift_open: shift tercatat di cabang tempat barber bertugas hari ini
do $do$ declare d text;
begin
  select pg_get_functiondef('public.shift_open(jsonb)'::regprocedure) into d;
  if position('barber_branch_on' in d) > 0 then return; end if;
  if position($a$values (v_id, v_b, (select branch_id from barbers where id = v_b), v_today, now(),$a$ in d) = 0 then
    raise exception 'Anchor shift_open';
  end if;
  d := replace(d, $a$values (v_id, v_b, (select branch_id from barbers where id = v_b), v_today, now(),$a$,
                  $b$values (v_id, v_b, barber_branch_on(v_b, v_today), v_today, now(),$b$);
  execute d;
end $do$;

-- shift_target: manajer juga boleh mengatur shift barber yang bertugas di cabangnya hari ini
do $do$ declare d text;
begin
  select pg_get_functiondef('public.shift_target(text)'::regprocedure) into d;
  if position('barber_branch_on' in d) > 0 then return; end if;
  if position($a$(select branch_id from barbers where id = v_target) is distinct from v_branch then$a$ in d) = 0 then
    raise exception 'Anchor shift_target';
  end if;
  d := replace(d, $a$(select branch_id from barbers where id = v_target) is distinct from v_branch then$a$,
    $b$(select branch_id from barbers where id = v_target) is distinct from v_branch
       and barber_branch_on(v_target, (now() at time zone 'Asia/Jakarta')::date) is distinct from v_branch then$b$);
  execute d;
end $do$;

-- create_transaction: cabang transaksi = cabang shift yang sedang dibuka (selain Owner)
do $do$ declare d text;
begin
  select pg_get_functiondef('public.create_transaction(jsonb)'::regprocedure) into d;
  if position('sh_b.branch_id' in d) > 0 then return; end if;
  if position($a$  else
    v_branch := my_branch();
    if v_branch is null and exists (select 1 from branches where is_active) then$a$ in d) = 0 then
    raise exception 'Anchor create_transaction';
  end if;
  d := replace(d, $a$  else
    v_branch := my_branch();
    if v_branch is null and exists (select 1 from branches where is_active) then$a$,
    $b$  else
    v_branch := coalesce((select sh_b.branch_id from barber_shifts sh_b where sh_b.id = v_my_shift), my_branch());
    if v_branch is null and exists (select 1 from branches where is_active) then$b$);
  execute d;
end $do$;

-- public_booking_options: daftar cabang aktif
do $do$ declare d text;
begin
  select pg_get_functiondef('public.public_booking_options()'::regprocedure) into d;
  if position('''branches''' in d) > 0 then return; end if;
  if position($a$'max_days', 30,$a$ in d) = 0 then raise exception 'Anchor public_booking_options'; end if;
  d := replace(d, $a$'max_days', 30,$a$,
    $b$'max_days', 30,
    'branches', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', br.id, 'name', br.name, 'address', br.address) order by br.name), '[]'::jsonb)
      from branches br where br.is_active),$b$);
  execute d;
end $do$;

-- public_create_booking: barber harus bertugas di cabang yang dipilih pada tanggal tersebut
do $do$ declare d text;
begin
  select pg_get_functiondef('public.public_create_booking(jsonb)'::regprocedure) into d;
  if position('v_branch' in d) > 0 then return; end if;
  if position($a$  v_cust text; v_next int; v_queue text; v_cnt int;$a$ in d) = 0
     or position($a$  if coalesce((barber_day_quota(v_brb, v_date)->>'quota')::int, 2147483647)$a$ in d) = 0
     or position($a$                           appointment_date, appointment_time, status, notes, source)
  values (gen_id('APT'), 'booking', v_queue, v_cust, v_brb, v_srv, v_date, v_time, 'pending', v_notes, 'website');$a$ in d) = 0 then
    raise exception 'Anchor public_create_booking';
  end if;
  d := replace(d, $a$  v_cust text; v_next int; v_queue text; v_cnt int;$a$,
    $b$  v_cust text; v_next int; v_queue text; v_cnt int;
  v_branch text := nullif(payload->>'branch_id', ''); v_brb_branch text;$b$);
  d := replace(d, $a$  if coalesce((barber_day_quota(v_brb, v_date)->>'quota')::int, 2147483647)$a$,
    $b$  if v_branch is not null and not exists (select 1 from branches where id = v_branch and is_active) then
    raise exception 'Cabang tidak tersedia.';
  end if;
  v_brb_branch := barber_branch_on(v_brb, v_date);
  if v_branch is not null and v_brb_branch is not null and v_brb_branch <> v_branch then
    raise exception 'Barber tidak bertugas di cabang ini pada tanggal tersebut. Silakan pilih barber lain.';
  end if;
  v_branch := coalesce(v_branch, v_brb_branch);

  if coalesce((barber_day_quota(v_brb, v_date)->>'quota')::int, 2147483647)$b$);
  d := replace(d, $a$                           appointment_date, appointment_time, status, notes, source)
  values (gen_id('APT'), 'booking', v_queue, v_cust, v_brb, v_srv, v_date, v_time, 'pending', v_notes, 'website');$a$,
    $b$                           appointment_date, appointment_time, status, notes, source, branch_id)
  values (gen_id('APT'), 'booking', v_queue, v_cust, v_brb, v_srv, v_date, v_time, 'pending', v_notes, 'website', v_branch);$b$);
  execute d;
end $do$;

-- Barber yang bertugas pada tanggal tertentu (opsional: di cabang tertentu) untuk halaman booking online.
create or replace function public_day_barbers(p_date date, p_branch text default null) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v_today date := (now() at time zone 'Asia/Jakarta')::date; v_br text := nullif(p_branch, '');
begin
  if p_date is null or p_date < v_today or p_date > v_today + 30 then return '[]'::jsonb; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'name', b.name, 'specialty', b.specialty) order by b.name), '[]'::jsonb)
    from barbers b
    cross join lateral barber_window(b.id, p_date) w
    where b.status <> 'off' and b.staff_role <> 'cashier' and w.working
      and not exists (select 1 from barber_time_off t where t.barber_id = b.id and t.off_date = p_date
                       and (t.start_time = '' or t.end_time = ''))
      and (v_br is null or coalesce(barber_branch_on(b.id, p_date), v_br) = v_br));
end $$;
revoke all on function public_day_barbers(date, text) from public;
grant execute on function public_day_barbers(date, text) to anon, authenticated;
