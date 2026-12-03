insert into shop_settings(key, value) values ('shift_required', 'false') on conflict (key) do nothing;

create table if not exists barber_shifts (
  id text primary key,
  barber_id text not null references barbers(id) on delete cascade,
  branch_id text references branches(id) on delete set null,
  shift_date date not null,
  opened_at timestamptz not null default now(),
  closed_at timestamptz,
  duration_minutes int,
  open_lat numeric, open_lng numeric, open_acc numeric,
  close_lat numeric, close_lng numeric, close_acc numeric,
  open_note text not null default '',
  close_note text not null default '',
  forgot_close boolean not null default false,
  edited boolean not null default false,
  opened_by uuid, closed_by uuid
);
create index if not exists idx_shift_barber_date on barber_shifts(barber_id, shift_date);
alter table barber_shifts enable row level security;
revoke all on barber_shifts from anon, authenticated;
grant all on barber_shifts to service_role;

create or replace function shift_target(p_barber text) returns text
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_role text; v_my text; v_target text; v_branch text;
begin
  v_role := app_assert(array['owner','manager','admin','barber']);
  select id into v_my from barbers where user_id = auth.uid() limit 1;
  v_target := coalesce(nullif(p_barber, ''), v_my);
  if v_target is null then raise exception 'Akun Anda belum terhubung ke data barber/staf. Hubungi Owner.'; end if;
  if not exists (select 1 from barbers where id = v_target) then raise exception 'Data barber tidak ditemukan.'; end if;
  if v_target is distinct from v_my then
    if v_role not in ('owner', 'manager') then raise exception 'Anda hanya dapat membuka/menutup shift Anda sendiri.'; end if;
    v_branch := my_branch();
    if v_role = 'manager' and v_branch is not null and (select branch_id from barbers where id = v_target) is distinct from v_branch then
      raise exception 'Anda hanya dapat mengatur shift barber di cabang Anda.';
    end if;
  end if;
  return v_target;
end $$;
revoke all on function shift_target(text) from public, anon, authenticated;

create or replace function shift_open(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_b text; v_today date := (now() at time zone 'Asia/Jakarta')::date; v_name text; v_id text;
begin
  v_b := shift_target(payload->>'barber_id');
  perform pg_advisory_xact_lock(hashtext('bs_shift_' || v_b));
  update barber_shifts set closed_at = opened_at, duration_minutes = 0, forgot_close = true,
         close_note = 'Tidak ditutup (otomatis saat buka shift berikutnya)'
   where barber_id = v_b and closed_at is null and shift_date < v_today;
  if exists (select 1 from barber_shifts where barber_id = v_b and closed_at is null) then
    raise exception 'Shift masih terbuka. Tutup shift terlebih dahulu.';
  end if;
  v_id := gen_id('SHF');
  insert into barber_shifts(id, barber_id, branch_id, shift_date, opened_at, open_lat, open_lng, open_acc, open_note, opened_by)
  values (v_id, v_b, (select branch_id from barbers where id = v_b), v_today, now(),
          nullif(payload->>'lat', '')::numeric, nullif(payload->>'lng', '')::numeric, nullif(payload->>'acc', '')::numeric,
          left(trim(coalesce(payload->>'note', '')), 200), auth.uid());
  select name into v_name from barbers where id = v_b;
  perform log_activity('SHIFT_OPEN', 'Buka shift ' || v_name);
  return jsonb_build_object('success', true, 'id', v_id,
    'message', 'Shift ' || v_name || ' dibuka pukul ' || to_char(now() at time zone 'Asia/Jakarta', 'HH24:MI') || '. Selamat bekerja!');
end $$;
revoke all on function shift_open(jsonb) from public, anon;
grant execute on function shift_open(jsonb) to authenticated;

create or replace function shift_close(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_b text; s barber_shifts%rowtype; v_name text; v_min int;
begin
  v_b := shift_target(payload->>'barber_id');
  select * into s from barber_shifts where barber_id = v_b and closed_at is null order by opened_at desc limit 1 for update;
  if not found then raise exception 'Belum ada shift yang dibuka.'; end if;
  v_min := greatest(0, round(extract(epoch from (now() - s.opened_at)) / 60))::int;
  update barber_shifts set closed_at = now(), duration_minutes = v_min,
         close_lat = nullif(payload->>'lat', '')::numeric, close_lng = nullif(payload->>'lng', '')::numeric,
         close_acc = nullif(payload->>'acc', '')::numeric,
         close_note = left(trim(coalesce(payload->>'note', '')), 200), closed_by = auth.uid()
   where id = s.id;
  select name into v_name from barbers where id = v_b;
  perform log_activity('SHIFT_CLOSE', 'Tutup shift ' || v_name || ' (' || v_min || ' menit)');
  return jsonb_build_object('success', true,
    'message', 'Shift ' || v_name || ' ditutup. Durasi kerja ' || (v_min / 60) || ' jam ' || mod(v_min, 60) || ' menit.');
end $$;
revoke all on function shift_close(jsonb) from public, anon;
grant execute on function shift_close(jsonb) to authenticated;

create or replace function shift_update(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_role text; s barber_shifts%rowtype; v_open timestamptz; v_close timestamptz; v_date date;
begin
  v_role := app_assert(array['owner','manager']);
  select * into s from barber_shifts where id = payload->>'id' for update;
  if not found then raise exception 'Data shift tidak ditemukan.'; end if;
  perform shift_target(s.barber_id);
  begin
    v_date := coalesce(nullif(payload->>'shift_date', '')::date, s.shift_date);
    v_open := (v_date::text || ' ' || (payload->>'open_time'))::timestamp at time zone 'Asia/Jakarta';
    v_close := case when coalesce(payload->>'close_time', '') = '' then null
                    else (v_date::text || ' ' || (payload->>'close_time'))::timestamp at time zone 'Asia/Jakarta' end;
  exception when others then raise exception 'Format tanggal/jam tidak valid.';
  end;
  if v_close is not null and v_close < v_open then v_close := v_close + interval '1 day'; end if;
  if v_close is null and exists (select 1 from barber_shifts where barber_id = s.barber_id and closed_at is null and id <> s.id) then
    raise exception 'Barber ini masih punya shift lain yang terbuka.';
  end if;
  update barber_shifts set shift_date = v_date, opened_at = v_open, closed_at = v_close,
         duration_minutes = case when v_close is null then null else round(extract(epoch from (v_close - v_open)) / 60)::int end,
         forgot_close = false, edited = true,
         close_note = case when coalesce(payload->>'note', '') <> '' then left(trim(payload->>'note'), 200) else close_note end
   where id = s.id;
  perform log_activity('SHIFT_EDIT', 'Koreksi shift ' || (select name from barbers where id = s.barber_id) || ' tanggal ' || v_date);
  return jsonb_build_object('success', true, 'message', 'Jam shift berhasil dikoreksi.');
end $$;
revoke all on function shift_update(jsonb) from public, anon;
grant execute on function shift_update(jsonb) to authenticated;

create or replace function shift_delete(p_id text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s barber_shifts%rowtype;
begin
  perform app_assert(array['owner']);
  select * into s from barber_shifts where id = p_id;
  if not found then raise exception 'Data shift tidak ditemukan.'; end if;
  delete from barber_shifts where id = p_id;
  perform log_activity('SHIFT_DELETE', 'Hapus shift ' || (select name from barbers where id = s.barber_id) || ' tanggal ' || s.shift_date);
  return jsonb_build_object('success', true, 'message', 'Data shift dihapus.');
end $$;
revoke all on function shift_delete(text) from public, anon;
grant execute on function shift_delete(text) to authenticated;

do $do$ declare d text; begin
  select pg_get_functiondef('public.get_all_app_data()'::regprocedure) into d;
  if position('barberShifts' in d) = 0 then
    if position($a$    'settings', (select coalesce(jsonb_object_agg(ss.key, ss.value), '{}'::jsonb) from shop_settings ss)$a$ in d) = 0 then
      raise exception 'Anchor get_all_app_data';
    end if;
    d := replace(d, $a$    'settings', (select coalesce(jsonb_object_agg(ss.key, ss.value), '{}'::jsonb) from shop_settings ss)$a$,
      $b$    'barberShifts', (select coalesce(jsonb_agg(to_jsonb(sh) - array['open_lat','open_lng','open_acc','close_lat','close_lng','close_acc']
          || case when v_priv then jsonb_build_object('open_lat', sh.open_lat, 'open_lng', sh.open_lng, 'open_acc', sh.open_acc,
                                                       'close_lat', sh.close_lat, 'close_lng', sh.close_lng, 'close_acc', sh.close_acc)
                  else '{}'::jsonb end
          order by sh.opened_at), '[]'::jsonb)
        from barber_shifts sh
        where sh.shift_date >= (now() at time zone 'Asia/Jakarta')::date - 62
          and (v_priv and (v_branch is null or sh.branch_id = v_branch) or sh.barber_id = v_my_barber)),
    'settings', (select coalesce(jsonb_object_agg(ss.key, ss.value), '{}'::jsonb) from shop_settings ss)$b$);
    execute d;
  end if;
end $do$;

do $do$ declare d text; begin
  select pg_get_functiondef('public.create_transaction(jsonb)'::regprocedure) into d;
  if position('shift_required' in d) = 0 then
    if position($a$        raise exception 'Wajib memilih Barber yang melayani untuk layanan "%".', it->>'item_name';
      end if;$a$ in d) = 0 then raise exception 'Anchor shift create_transaction'; end if;
    d := replace(d, $a$        raise exception 'Wajib memilih Barber yang melayani untuk layanan "%".', it->>'item_name';
      end if;$a$, $b$        raise exception 'Wajib memilih Barber yang melayani untuk layanan "%".', it->>'item_name';
      end if;
      if coalesce((select value from shop_settings where key = 'shift_required'), 'true') <> 'false'
         and not exists (select 1 from barber_shifts sh where sh.barber_id = it->>'barber_id'
                          and sh.shift_date = (now() at time zone 'Asia/Jakarta')::date) then
        raise exception '% belum buka shift hari ini. Buka shift dulu sebelum mencatat layanan "%".',
          (select name from barbers where id = it->>'barber_id'), it->>'item_name';
      end if;$b$);
    execute d;
  end if;
end $do$;

do $do$ declare d text; begin
  select pg_get_functiondef('public.payroll_calc(text,text)'::regprocedure) into d;
  if position('shift_days' in d) = 0 then
    d := replace(d, E'  v_elig boolean := false; v_elig_note text := \'\'; v_elig_set boolean := false;\nbegin',
                    E'  v_elig boolean := false; v_elig_note text := \'\'; v_elig_set boolean := false;\n  v_sdays int := 0; v_sfull int := 0; v_smin int := 0; v_sforgot int := 0;\nbegin');
    d := replace(d, $a$  v_elig := coalesce(v_elig, false);$a$, $b$  v_elig := coalesce(v_elig, false);

  select count(*), count(*) filter (where m >= 480), coalesce(sum(m), 0), coalesce(sum(f), 0)
    into v_sdays, v_sfull, v_smin, v_sforgot
    from (select shift_date, sum(coalesce(duration_minutes, 0)) m, count(*) filter (where forgot_close) f
            from barber_shifts where barber_id = p_barber and to_char(shift_date, 'YYYY-MM') = p_month
           group by shift_date) x;$b$);
    d := replace(d, $a$'protection_note', coalesce(v_elig_note, ''),$a$,
      $b$'protection_note', coalesce(v_elig_note, ''),
    'shift_days', v_sdays, 'shift_full_days', v_sfull, 'shift_minutes', v_smin, 'shift_forgot', v_sforgot,$b$);
    if position('shift_days' in d) = 0 or position('v_sdays int' in d) = 0 then raise exception 'Anchor payroll_calc'; end if;
    execute d;
  end if;
end $do$;

create or replace function set_shift_required(p_on boolean) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform app_assert(array['owner']);
  insert into shop_settings(key, value) values ('shift_required', case when p_on then 'true' else 'false' end)
  on conflict (key) do update set value = excluded.value;
  perform log_activity('SHIFT_SETTING', case when p_on then 'Mewajibkan' else 'Tidak mewajibkan' end || ' buka shift sebelum transaksi');
  return jsonb_build_object('success', true, 'message',
    case when p_on then 'Barber wajib buka shift sebelum layanannya bisa dicatat di Kasir.'
         else 'Kewajiban buka shift di Kasir dimatikan.' end);
end $$;
revoke all on function set_shift_required(boolean) from public, anon;
grant execute on function set_shift_required(boolean) to authenticated;
