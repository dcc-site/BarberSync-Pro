-- Absensi & uang harian barber.
-- * Aturan per toko di shop_settings (kunci att_*), dengan nilai bawaan bila belum diisi.
--   Fitur mati (att_enabled bukan 'true') = tidak ada uang harian dan gaji tidak berubah.
-- * Jadwal bulanan per barber per tanggal (barber_rosters): shift, libur, atau sakit. Diatur Owner.
--   Jam shift disalin saat jadwal disimpan, sehingga perubahan jam shift tidak mengubah riwayat.
-- * Status harian dihitung otomatis dari jadwal bulanan dan buka/tutup shift (barber_shifts):
--   check-in = jam buka shift pertama hari itu, check-out = jam tutup shift terakhir hari itu.
-- * Uang harian masuk gaji bulanan sebagai komponen terpisah (bukan omset, tidak ikut bagi hasil).
-- * Koreksi jam shift wajib alasan; jam sebelum dan sesudah disimpan di barber_shift_edits.

-- ---------------------------------------------------------------------------------------------
-- Tabel
-- ---------------------------------------------------------------------------------------------
create table if not exists barber_rosters (
  barber_id text not null,
  roster_date date not null,
  kind text not null check (kind in ('shift', 'off', 'sick')),
  shift_code text not null default '',
  shift_name text not null default '',
  start_time text not null default '',
  end_time text not null default '',
  break_start text not null default '',
  break_end text not null default '',
  break_minutes int not null default 0 check (break_minutes between 0 and 720),
  note text not null default '',
  updated_by uuid,
  updated_at timestamptz not null default now(),
  tenant_id text not null default app_tenant_id() references tenants(id),
  primary key (barber_id, roster_date),
  foreign key (tenant_id, barber_id) references barbers(tenant_id, id) on delete cascade,
  check (kind <> 'shift' or (start_time ~ '^[0-9]{2}:[0-9]{2}$' and end_time ~ '^[0-9]{2}:[0-9]{2}$' and end_time > start_time)),
  check (kind <> 'sick' or length(trim(note)) > 0)
);
alter table barber_rosters enable row level security;
revoke all on barber_rosters from anon, authenticated;
grant select, insert, update, delete on barber_rosters to service_role;
grant select, insert, update, delete on barber_rosters to barbersync_app;
drop policy if exists tenant_isolation on barber_rosters;
create policy tenant_isolation on barber_rosters to barbersync_app
  using (tenant_id = (select app_tenant_id())) with check (tenant_id = (select app_tenant_id()));

create table if not exists barber_shift_edits (
  id text primary key,
  shift_id text not null,
  barber_id text not null,
  old_date date, old_open timestamptz, old_close timestamptz,
  new_date date, new_open timestamptz, new_close timestamptz,
  reason text not null check (length(trim(reason)) > 0),
  edited_by uuid,
  edited_at timestamptz not null default now(),
  tenant_id text not null default app_tenant_id() references tenants(id),
  foreign key (tenant_id, barber_id) references barbers(tenant_id, id) on delete cascade
);
create index if not exists barber_shift_edits_shift_idx on barber_shift_edits(shift_id);
alter table barber_shift_edits enable row level security;
revoke all on barber_shift_edits from anon, authenticated;
grant select, insert, update, delete on barber_shift_edits to service_role;
grant select, insert, update, delete on barber_shift_edits to barbersync_app;
drop policy if exists tenant_isolation on barber_shift_edits;
create policy tenant_isolation on barber_shift_edits to barbersync_app
  using (tenant_id = (select app_tenant_id())) with check (tenant_id = (select app_tenant_id()));

-- uang harian yang sudah dicatat di pencairan gaji
alter table commission_payouts add column if not exists allowance_amount numeric not null default 0;

-- ---------------------------------------------------------------------------------------------
-- Aturan per toko
-- ---------------------------------------------------------------------------------------------
create or replace function public.attendance_settings()
 returns jsonb language plpgsql stable security definer set search_path to 'public', 'pg_temp'
as $function$
declare v_types jsonb;
begin
  begin
    v_types := (select value::jsonb from shop_settings where key = 'att_shift_types');
  exception when others then v_types := null;
  end;
  if v_types is null or jsonb_typeof(v_types) <> 'array' or jsonb_array_length(v_types) = 0 then
    v_types := '[{"code":"S1","name":"Shift 1","start":"10:00","end":"21:00","break_start":"14:00","break_end":"18:00","break_minutes":180},
                 {"code":"S2","name":"Shift 2","start":"13:00","end":"21:00","break_start":"","break_end":"","break_minutes":0}]'::jsonb;
  end if;
  return jsonb_build_object(
    'enabled', coalesce((select value from shop_settings where key = 'att_enabled'), '') = 'true',
    'shift_types', v_types,
    'daily_allowance', shop_setting_num('att_daily_allowance', 10000),
    'leave_quota', shop_setting_num('att_leave_quota', 4)::int,
    'light_max', shop_setting_num('att_light_max', 15)::int,
    'late_max', shop_setting_num('att_late_max', 60)::int,
    'light_tolerance', shop_setting_num('att_light_tolerance', 2)::int,
    'offtime_limit', shop_setting_num('att_offtime_limit', 3)::int);
end $function$;
alter function public.attendance_settings() owner to barbersync_app;
revoke all on function public.attendance_settings() from public, anon;
grant execute on function public.attendance_settings() to authenticated;

create or replace function public.save_attendance_settings(payload jsonb)
 returns jsonb language plpgsql security definer set search_path to 'public', 'pg_temp'
as $function$
declare
  v_types jsonb := coalesce(payload->'shift_types', '[]'::jsonb); t jsonb; v_codes text[] := '{}';
  v_out jsonb := '[]'::jsonb; v_code text; v_name text; v_s text; v_e text; v_bs text; v_be text; v_bm int;
  v_num text; v_val numeric; v_light int; v_late int;
begin
  perform app_assert(array['owner']);
  if jsonb_typeof(v_types) <> 'array' or jsonb_array_length(v_types) = 0 then
    raise exception 'Minimal satu jenis shift harus diisi.';
  end if;
  if jsonb_array_length(v_types) > 6 then raise exception 'Maksimal 6 jenis shift.'; end if;
  for t in select value from jsonb_array_elements(v_types) loop
    v_code := upper(trim(coalesce(t->>'code', '')));
    v_name := trim(coalesce(t->>'name', ''));
    v_s := trim(coalesce(t->>'start', '')); v_e := trim(coalesce(t->>'end', ''));
    v_bs := trim(coalesce(t->>'break_start', '')); v_be := trim(coalesce(t->>'break_end', ''));
    v_bm := coalesce(nullif(trim(coalesce(t->>'break_minutes', '')), '')::int, 0);
    if v_code !~ '^[A-Z0-9]{1,6}$' then raise exception 'Kode shift harus 1-6 huruf/angka.'; end if;
    if v_code = any(v_codes) then raise exception 'Kode shift % dipakai lebih dari sekali.', v_code; end if;
    if v_name = '' then raise exception 'Nama shift % wajib diisi.', v_code; end if;
    if v_s !~ '^[0-2][0-9]:[0-5][0-9]$' or v_e !~ '^[0-2][0-9]:[0-5][0-9]$' or v_e <= v_s then
      raise exception 'Jam masuk dan pulang shift % tidak valid (jam pulang harus setelah jam masuk).', v_name;
    end if;
    if v_bm < 0 or v_bm > to_min(v_e) - to_min(v_s) then raise exception 'Lama istirahat shift % tidak valid.', v_name; end if;
    if v_bs <> '' or v_be <> '' then
      if v_bs !~ '^[0-2][0-9]:[0-5][0-9]$' or v_be !~ '^[0-2][0-9]:[0-5][0-9]$' or v_be <= v_bs or v_bs < v_s or v_be > v_e then
        raise exception 'Jendela istirahat shift % harus di dalam jam kerja.', v_name;
      end if;
      if v_bm > to_min(v_be) - to_min(v_bs) then raise exception 'Lama istirahat shift % melebihi jendela istirahat.', v_name; end if;
    end if;
    v_codes := v_codes || v_code;
    v_out := v_out || jsonb_build_array(jsonb_build_object('code', v_code, 'name', left(v_name, 30), 'start', v_s, 'end', v_e,
      'break_start', v_bs, 'break_end', v_be, 'break_minutes', v_bm));
  end loop;

  foreach v_num in array array['daily_allowance', 'leave_quota', 'light_max', 'late_max', 'light_tolerance', 'offtime_limit'] loop
    begin
      v_val := nullif(trim(coalesce(payload->>v_num, '')), '')::numeric;
    exception when others then raise exception 'Nilai % tidak valid.', v_num;
    end;
    if v_val is null or v_val < 0 or v_val <> trunc(v_val) then raise exception 'Nilai % harus angka bulat 0 atau lebih.', v_num; end if;
    if v_num <> 'daily_allowance' and v_val > 1000 then raise exception 'Nilai % terlalu besar.', v_num; end if;
    if v_num = 'daily_allowance' and v_val > 10000000 then raise exception 'Uang harian terlalu besar.'; end if;
  end loop;
  v_light := (payload->>'light_max')::int; v_late := (payload->>'late_max')::int;
  if v_light < 1 or v_late <= v_light then
    raise exception 'Batas telat ringan minimal 1 menit dan batas telat harus lebih besar dari batas telat ringan.';
  end if;

  insert into shop_settings(key, value) values
    ('att_enabled', case when coalesce(payload->>'enabled', '') in ('true', 't') then 'true' else 'false' end),
    ('att_shift_types', v_out::text),
    ('att_daily_allowance', (payload->>'daily_allowance')::numeric::bigint::text),
    ('att_leave_quota', (payload->>'leave_quota')::int::text),
    ('att_light_max', v_light::text),
    ('att_late_max', v_late::text),
    ('att_light_tolerance', (payload->>'light_tolerance')::int::text),
    ('att_offtime_limit', (payload->>'offtime_limit')::int::text)
  on conflict (tenant_id, key) do update set value = excluded.value;
  perform log_activity('ATTENDANCE_SETTINGS', 'Mengubah aturan absensi & uang harian');
  return jsonb_build_object('success', true, 'message', 'Aturan absensi berhasil disimpan.', 'settings', attendance_settings());
end $function$;
alter function public.save_attendance_settings(jsonb) owner to barbersync_app;
revoke all on function public.save_attendance_settings(jsonb) from public, anon;
grant execute on function public.save_attendance_settings(jsonb) to authenticated;

-- ---------------------------------------------------------------------------------------------
-- Jadwal bulanan (Owner)
-- payload: { barber_id, days: [ { date, kind: 'shift'|'off'|'sick'|'' , shift_code, note } ] }
-- kind kosong = hapus jadwal tanggal itu.
-- ---------------------------------------------------------------------------------------------
create or replace function public.save_barber_roster(payload jsonb)
 returns jsonb language plpgsql security definer set search_path to 'public', 'pg_temp'
as $function$
declare
  v_b text := payload->>'barber_id'; d jsonb; v_date date; v_kind text; v_code text; v_note text;
  v_types jsonb := attendance_settings()->'shift_types'; t jsonb; v_n int := 0;
begin
  perform app_assert(array['owner']);
  if not exists (select 1 from barbers where id = v_b and archived_at is null) then
    raise exception 'Data barber tidak ditemukan.';
  end if;
  if jsonb_typeof(payload->'days') <> 'array' then raise exception 'Data jadwal tidak valid.'; end if;
  if jsonb_array_length(payload->'days') > 62 then raise exception 'Maksimal 62 tanggal sekali simpan.'; end if;
  for d in select value from jsonb_array_elements(payload->'days') loop
    begin
      v_date := (d->>'date')::date;
    exception when others then raise exception 'Tanggal jadwal tidak valid.';
    end;
    if v_date is null then raise exception 'Tanggal jadwal tidak valid.'; end if;
    v_kind := coalesce(d->>'kind', '');
    v_note := left(trim(coalesce(d->>'note', '')), 200);
    if v_kind = '' then
      delete from barber_rosters where barber_id = v_b and roster_date = v_date;
    elsif v_kind = 'shift' then
      v_code := upper(trim(coalesce(d->>'shift_code', '')));
      select value into t from jsonb_array_elements(v_types) where value->>'code' = v_code;
      if t is null then raise exception 'Jenis shift % tidak ada di aturan toko.', v_code; end if;
      insert into barber_rosters(barber_id, roster_date, kind, shift_code, shift_name, start_time, end_time,
                                 break_start, break_end, break_minutes, note, updated_by, updated_at)
      values (v_b, v_date, 'shift', v_code, t->>'name', t->>'start', t->>'end',
              coalesce(t->>'break_start', ''), coalesce(t->>'break_end', ''), coalesce((t->>'break_minutes')::int, 0),
              v_note, auth.uid(), now())
      on conflict (barber_id, roster_date) do update set kind = excluded.kind, shift_code = excluded.shift_code,
        shift_name = excluded.shift_name, start_time = excluded.start_time, end_time = excluded.end_time,
        break_start = excluded.break_start, break_end = excluded.break_end, break_minutes = excluded.break_minutes,
        note = excluded.note, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
      t := null;
    elsif v_kind in ('off', 'sick') then
      if v_kind = 'sick' and v_note = '' then
        raise exception 'Izin sakit tanggal % wajib diberi catatan (misalnya keterangan surat dokter).', to_char(v_date, 'DD-MM-YYYY');
      end if;
      insert into barber_rosters(barber_id, roster_date, kind, note, updated_by, updated_at)
      values (v_b, v_date, v_kind, v_note, auth.uid(), now())
      on conflict (barber_id, roster_date) do update set kind = excluded.kind, shift_code = '', shift_name = '',
        start_time = '', end_time = '', break_start = '', break_end = '', break_minutes = 0,
        note = excluded.note, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
    else
      raise exception 'Jenis jadwal tidak valid.';
    end if;
    v_n := v_n + 1;
  end loop;
  perform log_activity('ROSTER_SAVE', 'Mengubah jadwal bulanan ' || (select name from barbers where id = v_b) || ' (' || v_n || ' tanggal)');
  return jsonb_build_object('success', true, 'message', 'Jadwal bulanan berhasil disimpan.');
end $function$;
alter function public.save_barber_roster(jsonb) owner to barbersync_app;
revoke all on function public.save_barber_roster(jsonb) from public, anon;
grant execute on function public.save_barber_roster(jsonb) to authenticated;

-- ---------------------------------------------------------------------------------------------
-- Status harian satu barber satu bulan (dipakai rekap dan gaji; tanpa pemeriksaan akses)
-- status: on_time, light, light_over (telat ringan melewati toleransi), late, absent, off, sick,
--         pending (hari ini, belum lewat batas), upcoming (belum tiba), unscheduled (tidak ada jadwal)
-- ---------------------------------------------------------------------------------------------
create or replace function public.attendance_days(p_barber text, p_month text)
 returns table(day date, kind text, shift_code text, shift_name text, start_time text, end_time text,
               break_start text, break_end text, break_minutes int, note text,
               check_in text, check_out text, late_min int, early_min int, violation_min int,
               status text, light_seq int, allowance numeric, provisional boolean, no_checkout boolean,
               corrected boolean, branch_id text)
 language plpgsql stable security definer set search_path to 'public', 'pg_temp'
as $function$
declare
  cfg jsonb := attendance_settings();
  v_on boolean := (cfg->>'enabled')::boolean;
  v_amt numeric := (cfg->>'daily_allowance')::numeric;
  v_light int := (cfg->>'light_max')::int; v_late int := (cfg->>'late_max')::int; v_tol int := (cfg->>'light_tolerance')::int;
  v_first date; v_last date; v_today date := (now() at time zone 'Asia/Jakarta')::date;
  v_now int := extract(hour from now() at time zone 'Asia/Jakarta')::int * 60 + extract(minute from now() at time zone 'Asia/Jakarta')::int;
  v_home text; v_nlight int := 0; r record; s record; v_in int; v_out int;
begin
  if p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then raise exception 'Periode bulan tidak valid.'; end if;
  v_first := (p_month || '-01')::date;
  v_last := (v_first + interval '1 month' - interval '1 day')::date;
  select b.branch_id into v_home from barbers b where b.id = p_barber;

  for r in
    select g::date d, ro.* from generate_series(v_first, v_last, interval '1 day') g
      left join barber_rosters ro on ro.barber_id = p_barber and ro.roster_date = g::date
     order by g
  loop
    day := r.d; kind := coalesce(r.kind, ''); shift_code := coalesce(r.shift_code, ''); shift_name := coalesce(r.shift_name, '');
    start_time := coalesce(r.start_time, ''); end_time := coalesce(r.end_time, '');
    break_start := coalesce(r.break_start, ''); break_end := coalesce(r.break_end, ''); break_minutes := coalesce(r.break_minutes, 0);
    note := coalesce(r.note, '');
    check_in := null; check_out := null; late_min := 0; early_min := 0; violation_min := 0;
    light_seq := null; allowance := 0; provisional := false; no_checkout := false; corrected := false;

    select min(sh.opened_at) first_in,
           bool_or(sh.closed_at is null) any_open,
           max(sh.closed_at) filter (where not sh.forgot_close or sh.edited) last_out,
           bool_or(sh.forgot_close and not sh.edited) forgot,
           bool_or(sh.edited) edited,
           (array_agg(sh.branch_id order by sh.opened_at))[1] first_branch
      into s
      from barber_shifts sh where sh.barber_id = p_barber and sh.shift_date = r.d;
    branch_id := coalesce(s.first_branch, v_home);
    corrected := coalesce(s.edited, false);
    if s.first_in is not null then
      check_in := to_char(s.first_in at time zone 'Asia/Jakarta', 'HH24:MI');
      v_in := to_min(check_in);
    else
      v_in := null;
    end if;
    if s.first_in is not null and not s.any_open and s.last_out is not null then
      check_out := to_char(s.last_out at time zone 'Asia/Jakarta', 'HH24:MI');
      v_out := to_min(check_out);
      if (s.last_out at time zone 'Asia/Jakarta')::date > r.d then v_out := v_out + 1440; end if;
    else
      v_out := null;
    end if;

    if kind = 'off' then
      status := 'off';
    elsif kind = 'sick' then
      status := 'sick';
    elsif kind = '' then
      status := 'unscheduled';
    elsif r.d > v_today then
      status := 'upcoming';
    else
      if v_in is null then
        if r.d = v_today and v_now <= to_min(start_time) + v_late then status := 'pending';
        else status := 'absent'; end if;
      else
        late_min := greatest(v_in - to_min(start_time), 0);
        if v_out is not null then
          early_min := greatest(to_min(end_time) - v_out, 0);
        elsif r.d = v_today and s.any_open then
          provisional := true;
        else
          no_checkout := true;   -- lupa absen pulang: pulang cepat tidak bisa dihitung, perlu koreksi
        end if;
        violation_min := late_min + early_min;
        if violation_min = 0 then status := 'on_time';
        elsif violation_min <= v_light then
          v_nlight := v_nlight + 1; light_seq := v_nlight;
          status := case when v_nlight <= v_tol then 'light' else 'light_over' end;
        elsif violation_min <= v_late then status := 'late';
        else status := 'absent';
        end if;
        -- hari ini dan shift masih terbuka: status sementara (pulang cepat belum diketahui)
        if provisional and status in ('light', 'light_over') then
          v_nlight := v_nlight - 1;
          status := 'pending'; light_seq := null;
        elsif provisional and status = 'on_time' then
          status := 'pending';
        end if;
      end if;
    end if;

    if v_on and status in ('on_time', 'light') and not no_checkout and not provisional then
      allowance := v_amt;
    end if;
    return next;
  end loop;
end $function$;
alter function public.attendance_days(text, text) owner to barbersync_app;
revoke all on function public.attendance_days(text, text) from public, anon, authenticated;

-- Ringkasan bulanan dari attendance_days
create or replace function public.attendance_summary(p_barber text, p_month text)
 returns jsonb language plpgsql stable security definer set search_path to 'public', 'pg_temp'
as $function$
declare cfg jsonb := attendance_settings(); x jsonb; v_off int; v_not int;
begin
  select jsonb_build_object(
    'scheduled_days', count(*) filter (where d.kind = 'shift'),
    'present_days', count(*) filter (where d.kind = 'shift' and d.check_in is not null),
    'off_days', count(*) filter (where d.kind = 'off'),
    'sick_days', count(*) filter (where d.kind = 'sick'),
    'on_time', count(*) filter (where d.status = 'on_time'),
    'light_total', count(*) filter (where d.status in ('light', 'light_over')),
    'light_tolerated', count(*) filter (where d.status = 'light'),
    'light_over', count(*) filter (where d.status = 'light_over'),
    'late', count(*) filter (where d.status = 'late'),
    'absent', count(*) filter (where d.status = 'absent'),
    'no_checkout', count(*) filter (where d.no_checkout),
    'unscheduled_worked', count(*) filter (where d.kind = '' and d.check_in is not null),
    'allowance_days', count(*) filter (where d.allowance > 0),
    'allowance_total', coalesce(sum(d.allowance), 0))
    into x from attendance_days(p_barber, p_month) d;
  v_off := (x->>'off_days')::int;
  v_not := (x->>'light_over')::int + (x->>'late')::int + (x->>'absent')::int;
  return x || jsonb_build_object(
    'not_on_time', v_not,
    'leave_quota', (cfg->>'leave_quota')::int,
    'leave_over', greatest(v_off - (cfg->>'leave_quota')::int, 0),
    'offtime_limit', (cfg->>'offtime_limit')::int,
    'warn_not_on_time', v_not > (cfg->>'offtime_limit')::int,
    'warn_leave', v_off > (cfg->>'leave_quota')::int);
end $function$;
alter function public.attendance_summary(text, text) owner to barbersync_app;
revoke all on function public.attendance_summary(text, text) from public, anon, authenticated;

-- Rekap untuk aplikasi. Owner & Manager: semua barber (atau p_barber). Staf lain: hanya dirinya.
create or replace function public.attendance_month(p_month text, p_barber text default null)
 returns jsonb language plpgsql stable security definer set search_path to 'public', 'pg_temp'
as $function$
declare v_role text; v_my text; v_priv boolean; res jsonb := '[]'::jsonb; b record; v_days jsonb;
begin
  v_role := app_assert_view(array['owner', 'manager', 'admin', 'barber']);
  if p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then raise exception 'Periode bulan tidak valid.'; end if;
  select id into v_my from barbers where user_id = auth.uid() limit 1;
  v_priv := v_role in ('owner', 'manager');
  if not v_priv and v_my is null then
    raise exception 'Akun Anda belum terdaftar sebagai staf.';
  end if;
  for b in
    select x.id, x.name, x.branch_id, x.staff_role from barbers x
     where (x.archived_at is null or p_month <= left(x.archived_at, 7))
       and (case when v_priv then (p_barber is null or x.id = p_barber) else x.id = v_my end)
     order by x.name
  loop
    -- data harian dikirim bila diminta satu barber, atau untuk staf yang melihat dirinya sendiri
    if p_barber is not null or not v_priv then
      select coalesce(jsonb_agg(to_jsonb(d) order by d.day), '[]'::jsonb) into v_days from attendance_days(b.id, p_month) d;
    else
      v_days := null;
    end if;
    res := res || jsonb_build_array(jsonb_build_object(
      'barber_id', b.id, 'name', b.name, 'branch_id', b.branch_id, 'staff_role', b.staff_role,
      'summary', attendance_summary(b.id, p_month), 'days', v_days));
  end loop;
  return jsonb_build_object('month', p_month, 'settings', attendance_settings(), 'today', today_wib(), 'barbers', res);
end $function$;
alter function public.attendance_month(text, text) owner to barbersync_app;
revoke all on function public.attendance_month(text, text) from public, anon;
grant execute on function public.attendance_month(text, text) to authenticated;

-- Jadwal bulanan untuk diedit Owner (semua barber, satu bulan)
create or replace function public.roster_month(p_month text)
 returns jsonb language plpgsql stable security definer set search_path to 'public', 'pg_temp'
as $function$
declare v_role text; v_first date; v_my text;
begin
  v_role := app_assert_view(array['owner', 'manager', 'admin', 'barber']);
  if p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then raise exception 'Periode bulan tidak valid.'; end if;
  v_first := (p_month || '-01')::date;
  select id into v_my from barbers where user_id = auth.uid() limit 1;
  return jsonb_build_object('month', p_month, 'settings', attendance_settings(),
    'rows', (select coalesce(jsonb_agg(jsonb_build_object('barber_id', ro.barber_id, 'date', ro.roster_date, 'kind', ro.kind,
                'shift_code', ro.shift_code, 'shift_name', ro.shift_name, 'start_time', ro.start_time, 'end_time', ro.end_time,
                'break_start', ro.break_start, 'break_end', ro.break_end, 'break_minutes', ro.break_minutes, 'note', ro.note)
              order by ro.barber_id, ro.roster_date), '[]'::jsonb)
       from barber_rosters ro
      where ro.roster_date >= v_first and ro.roster_date < (v_first + interval '1 month')::date
        and (v_role in ('owner', 'manager') or ro.barber_id = v_my)));
end $function$;
alter function public.roster_month(text) owner to barbersync_app;
revoke all on function public.roster_month(text) from public, anon;
grant execute on function public.roster_month(text) to authenticated;

-- Riwayat koreksi jam shift satu barber satu bulan (Owner & Manager, atau barber itu sendiri)
create or replace function public.shift_edit_history(p_month text, p_barber text)
 returns jsonb language plpgsql stable security definer set search_path to 'public', 'pg_temp'
as $function$
declare v_role text; v_my text;
begin
  v_role := app_assert_view(array['owner', 'manager', 'admin', 'barber']);
  if p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then raise exception 'Periode bulan tidak valid.'; end if;
  select id into v_my from barbers where user_id = auth.uid() limit 1;
  if v_role not in ('owner', 'manager') and p_barber is distinct from v_my then
    raise exception 'Akses ditolak: Anda hanya dapat melihat data Anda sendiri.';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object(
      'id', e.id, 'shift_id', e.shift_id, 'old_date', e.old_date, 'new_date', e.new_date,
      'old_open', to_char(e.old_open at time zone 'Asia/Jakarta', 'HH24:MI'),
      'old_close', to_char(e.old_close at time zone 'Asia/Jakarta', 'HH24:MI'),
      'new_open', to_char(e.new_open at time zone 'Asia/Jakarta', 'HH24:MI'),
      'new_close', to_char(e.new_close at time zone 'Asia/Jakarta', 'HH24:MI'),
      'reason', e.reason, 'edited_by', coalesce(p.name, ''),
      'edited_at', to_char(e.edited_at at time zone 'Asia/Jakarta', 'YYYY-MM-DD HH24:MI'))
      order by e.edited_at desc), '[]'::jsonb)
    from barber_shift_edits e left join profiles p on p.id = e.edited_by
   where e.barber_id = p_barber
     and (to_char(e.old_date, 'YYYY-MM') = p_month or to_char(e.new_date, 'YYYY-MM') = p_month));
end $function$;
alter function public.shift_edit_history(text, text) owner to barbersync_app;
revoke all on function public.shift_edit_history(text, text) from public, anon;
grant execute on function public.shift_edit_history(text, text) to authenticated;

-- ---------------------------------------------------------------------------------------------
-- Penyesuaian fungsi yang sudah ada
-- ---------------------------------------------------------------------------------------------
create or replace function pg_temp.tambal(p_fn text, p_old text, p_new text) returns void
language plpgsql as $f$
declare d text := pg_get_functiondef(p_fn::regprocedure);
begin
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor % tidak ditemukan / tidak unik: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $f$;

-- Koreksi jam shift: alasan wajib, jam sebelum & sesudah disimpan
select pg_temp.tambal('public.shift_update(jsonb)',
  $a$  perform shift_target(s.barber_id);
$a$,
  $b$  perform shift_target(s.barber_id);
  if length(trim(coalesce(payload->>'note', ''))) = 0 then
    raise exception 'Alasan koreksi wajib diisi.';
  end if;
$b$);
select pg_temp.tambal('public.shift_update(jsonb)',
  $a$  perform log_activity('SHIFT_EDIT',$a$,
  $b$  insert into barber_shift_edits(id, shift_id, barber_id, old_date, old_open, old_close, new_date, new_open, new_close,
                                  reason, edited_by, edited_at)
  values (gen_id('SHE'), s.id, s.barber_id, s.shift_date, s.opened_at, s.closed_at, v_date, v_open, v_close,
          left(trim(payload->>'note'), 200), auth.uid(), now());
  perform log_activity('SHIFT_EDIT',$b$);

-- Gaji: uang harian sebagai komponen terpisah
select pg_temp.tambal('public.payroll_split(text,text)',
  $a$v_order text[]; res jsonb := '[]'::jsonb; v_share numeric;$a$,
  $b$v_order text[]; res jsonb := '[]'::jsonb; v_share numeric; v_allow numeric := 0; v_pallow numeric := 0;
  v_att boolean := (attendance_settings()->>'enabled')::boolean;$b$);
select pg_temp.tambal('public.payroll_calc(text,text)',
  $a$v_adv numeric := 0; v_adv_cnt int := 0; v_net numeric;$a$,
  $b$v_adv numeric := 0; v_adv_cnt int := 0; v_net numeric; v_allow numeric := 0; v_pallow numeric := 0;$b$);
select pg_temp.tambal('public.payroll_calc(text,text)',
  $a$  v_total := v_base + v_comm + v_prot + v_bonus;$a$,
  $b$  if (attendance_settings()->>'enabled')::boolean then
    select coalesce(sum(d.allowance), 0) into v_allow from attendance_days(p_barber, p_month) d;
  end if;
  v_total := v_base + v_comm + v_prot + v_bonus + v_allow;$b$);
select pg_temp.tambal(f, $a$coalesce(sum(bonus_amount), 0)$a$, $b$coalesce(sum(bonus_amount), 0), coalesce(sum(allowance_amount), 0)$b$)
  from unnest(array['public.payroll_calc(text,text)', 'public.payroll_split(text,text)']) f;
select pg_temp.tambal(f, $a$into v_paid, v_unpaid, v_pbase, v_pcomm, v_pbonus$a$, $b$into v_paid, v_unpaid, v_pbase, v_pcomm, v_pbonus, v_pallow$b$)
  from unnest(array['public.payroll_calc(text,text)', 'public.payroll_split(text,text)']) f;
select pg_temp.tambal('public.payroll_calc(text,text)',
  $a$'remaining_bonus', greatest(v_bonus - v_pbonus, 0));$a$,
  $b$'remaining_bonus', greatest(v_bonus - v_pbonus, 0),
    'allowance', v_allow, 'remaining_allowance', greatest(v_allow - v_pallow, 0));$b$);

-- per cabang: uang harian mengikuti cabang shift pada hari itu
select pg_temp.tambal('public.payroll_split(text,text)',
  $a$    v_total := v_base + v_comm + v_prot + v_bonus;$a$,
  $b$    v_allow := 0;
    if v_att then
      select coalesce(sum(d.allowance), 0) into v_allow from attendance_days(p_barber, p_month) d
       where coalesce(d.branch_id, v_home) = br;
    end if;
    v_total := v_base + v_comm + v_prot + v_bonus + v_allow;$b$);
select pg_temp.tambal('public.payroll_split(text,text)',
  $a$'remaining_bonus', greatest(v_bonus - v_pbonus, 0))) || res;$a$,
  $b$'remaining_bonus', greatest(v_bonus - v_pbonus, 0),
      'allowance', v_allow, 'allowance_full', g->'allowance', 'remaining_allowance', greatest(v_allow - v_pallow, 0))) || res;$b$);

-- Pencairan gaji mencatat uang harian
select pg_temp.tambal('public.create_commission_payout(jsonb)',
  $a$  v_base numeric := coalesce(nullif(payload->>'base_salary', '')::numeric, 0);$a$,
  $b$  v_base numeric := coalesce(nullif(payload->>'base_salary', '')::numeric, 0);
  v_allow numeric := coalesce(nullif(payload->>'allowance_amount', '')::numeric, 0);$b$);
select pg_temp.tambal('public.create_commission_payout(jsonb)',
  $a$if v_comm < 0 or v_bonus < 0 or v_base < 0 then$a$, $b$if v_comm < 0 or v_bonus < 0 or v_base < 0 or v_allow < 0 then$b$);
select pg_temp.tambal('public.create_commission_payout(jsonb)',
  $a$v_total := v_base + v_comm + v_bonus;$a$, $b$v_total := v_base + v_comm + v_bonus + v_allow;$b$);
select pg_temp.tambal('public.create_commission_payout(jsonb)',
  $a$bonus_amount, total_paid, status, paid_at, recorded_by, branch_id, notes, created_at)$a$,
  $b$bonus_amount, allowance_amount, total_paid, status, paid_at, recorded_by, branch_id, notes, created_at)$b$);
select pg_temp.tambal('public.create_commission_payout(jsonb)',
  $a$v_bonus, v_total, v_status,$a$, $b$v_bonus, v_allow, v_total, v_status,$b$);
