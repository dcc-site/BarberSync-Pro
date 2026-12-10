-- Paket langganan per toko (Basic / Pro / Bisnis) dan masa aktif.
--
-- * plans: daftar paket. Isi fitur (id modul aplikasi), batas cabang dan staf, harga per bulan.
--   Fitur yang tidak disebut di paket mana pun selalu boleh. Paket 'internal' (tidak dijual)
--   untuk toko utama: semua fitur, tanpa batas.
-- * tenants.plan / plan_until / is_trial / extra_branches / extra_staff / discount_pct / plan_note.
--   plan_until kosong = tanpa batas waktu. Status langganan:
--   - active : plan_until kosong atau belum lewat;
--   - grace  : sudah lewat, masih dalam masa tenggang 7 hari (semua tetap berjalan);
--   - expired: lewat masa tenggang -> HANYA BACA. app_assert() menolak semua aksi yang memakai
--     daftar peran (simpan, transaksi, dll.); data tetap bisa dilihat (get_all_app_data,
--     laporan gaji/shift/bon lewat app_assert_view()).
-- * Fitur dikunci di database:
--   - has_module / require_module / require_any_module ikut memeriksa paket (booking, antrean,
--     jadwal, slot booking, bon, komisi, kasir);
--   - pengeluaran, bon, hak akses per jabatan, dan slot booking diperiksa lewat plan_assert();
--   - booking online publik menolak bila toko tidak punya fitur booking atau langganannya habis;
--   - poin pelanggan tidak bertambah dan tidak bisa ditukar tanpa fitur loyalty;
--   - batas staf (barber yang tidak diarsipkan) dan cabang aktif sesuai paket + tambahan.
-- * Toko yang sudah ada tidak terganggu: toko utama -> 'internal', toko lain -> 'bisnis', tanpa
--   batas waktu. Toko baru dari platform_create_tenant: masa coba Pro 14 hari.
-- * platform_settings: pengaturan platform (mis. 'contact_wa' untuk tombol upgrade), diisi lewat
--   SQL Editor, bukan dari repo.
-- * Fungsi baru untuk edge function platform-tenants: platform_set_tenant_plan, platform_list_plans.

create table if not exists plans (
  id text primary key,
  name text not null,
  sort int not null default 0,
  is_public boolean not null default true,
  price_month int not null default 0,
  max_branches int not null,
  max_staff int not null,
  features text[] not null
);
alter table plans enable row level security;
revoke all on plans from anon, authenticated;
grant all on plans to service_role;
grant select on plans to barbersync_app;
drop policy if exists app_read on plans;
create policy app_read on plans for select to barbersync_app using (true);

insert into plans(id, name, sort, is_public, price_month, max_branches, max_staff, features) values
  ('basic', 'Basic', 1, true, 99000, 1, 3,
   array['dashboard','pos','transactions','shifts','customers','barbers','services','products',
         'commissions','reports','settings','branches']),
  ('pro', 'Pro', 2, true, 199000, 1, 10,
   array['dashboard','pos','transactions','shifts','customers','barbers','services','products',
         'commissions','reports','settings','branches',
         'booking','queue','schedule','booking_slots','advances','expenses','loyalty']),
  ('bisnis', 'Bisnis', 3, true, 349000, 2, 25,
   array['dashboard','pos','transactions','shifts','customers','barbers','services','products',
         'commissions','reports','settings','branches',
         'booking','queue','schedule','booking_slots','advances','expenses','loyalty','permissions']),
  ('internal', 'Internal', 9, false, 0, 999, 9999,
   array['dashboard','pos','transactions','shifts','customers','barbers','services','products',
         'commissions','reports','settings','branches',
         'booking','queue','schedule','booking_slots','advances','expenses','loyalty','permissions'])
on conflict (id) do nothing;

create table if not exists platform_settings (
  key text primary key,
  value text not null default ''
);
alter table platform_settings enable row level security;
revoke all on platform_settings from anon, authenticated;
grant all on platform_settings to service_role;
grant select on platform_settings to barbersync_app;
drop policy if exists app_read on platform_settings;
create policy app_read on platform_settings for select to barbersync_app using (true);

alter table tenants
  add column if not exists plan text not null default 'pro' references plans(id),
  add column if not exists plan_until date,
  add column if not exists is_trial boolean not null default false,
  add column if not exists extra_branches int not null default 0 check (extra_branches >= 0),
  add column if not exists extra_staff int not null default 0 check (extra_staff >= 0),
  add column if not exists discount_pct int not null default 0 check (discount_pct between 0 and 100),
  add column if not exists plan_note text not null default '';
update tenants set plan = case when is_default then 'internal' else 'bisnis' end,
                   plan_until = null, is_trial = false;

-- 1. status & isi paket
create or replace function tenant_plan_status(p_tenant text) returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select case
    when t.plan_until is null or today_wib()::date <= t.plan_until then 'active'
    when today_wib()::date <= t.plan_until + 7 then 'grace'
    else 'expired' end
  from tenants t where t.id = p_tenant
$$;

create or replace function plan_has(p_feature text) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select p_feature = any(pl.features) from tenants t join plans pl on pl.id = t.plan
                    where t.id = app_tenant_id()), false)
      or not exists (select 1 from plans where p_feature = any(features))
$$;

create or replace function plan_feature_label(p_feature text) returns text
language sql immutable set search_path = public, pg_temp as $$
  select case p_feature
    when 'booking' then 'Booking online' when 'queue' then 'Antrean'
    when 'schedule' then 'Jadwal kerja barber' when 'booking_slots' then 'Slot booking barber'
    when 'advances' then 'Bon karyawan' when 'expenses' then 'Pengeluaran'
    when 'loyalty' then 'Poin pelanggan' when 'permissions' then 'Hak akses per jabatan'
    else p_feature end
$$;

create or replace function plan_assert(p_feature text) returns void
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v_cur text; v_up text;
begin
  if plan_has(p_feature) then return; end if;
  select pl.name into v_cur from tenants t join plans pl on pl.id = t.plan where t.id = app_tenant_id();
  select name into v_up from plans where is_public and p_feature = any(features) order by sort limit 1;
  raise exception 'Fitur % belum termasuk paket % toko Anda. Upgrade ke paket % untuk memakainya.',
    plan_feature_label(p_feature), coalesce(v_cur, '-'), coalesce(v_up, 'yang lebih tinggi');
end $$;

create or replace function tenant_plan_info() returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare t tenants%rowtype; pl plans%rowtype; v_today date := today_wib()::date;
begin
  select * into t from tenants where id = app_tenant_id();
  if not found then return null; end if;
  select * into pl from plans where id = t.plan;
  return jsonb_build_object(
    'plan', pl.id, 'plan_name', pl.name, 'is_trial', t.is_trial,
    'until', t.plan_until, 'grace_until', t.plan_until + 7,
    'days_left', t.plan_until - v_today,
    'status', tenant_plan_status(t.id),
    'features', to_jsonb(pl.features),
    'locked', (select coalesce(jsonb_agg(distinct f), '[]'::jsonb) from plans p2, unnest(p2.features) f
                where not (f = any(pl.features))),
    'upgrade', (select coalesce(jsonb_object_agg(f, (select p3.name from plans p3 where p3.is_public and f = any(p3.features)
                                                     order by p3.sort limit 1)), '{}'::jsonb)
                  from (select distinct f from plans p2, unnest(p2.features) f where not (f = any(pl.features))) x),
    'max_branches', pl.max_branches + t.extra_branches,
    'max_staff', pl.max_staff + t.extra_staff,
    'used_branches', (select count(*) from branches where is_active),
    'used_staff', (select count(*) from barbers where archived_at is null),
    'contact_wa', coalesce((select value from platform_settings where key = 'contact_wa'), ''));
end $$;

-- 2. hanya-baca saat langganan habis
create or replace function app_assert_view(allowed text[]) returns text
language plpgsql security definer set search_path = public as $$
declare p profiles%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Sesi berakhir, silakan masuk lagi';
  end if;
  select * into p from profiles where id = auth.uid();
  if not found then
    raise exception 'Sesi tidak valid, silakan masuk lagi';
  end if;
  if lower(p.status) <> 'active' then
    raise exception 'Akun Anda sedang dinonaktifkan. Hubungi Admin.';
  end if;
  if not exists (select 1 from tenants where id = p.tenant_id and status = 'active') then
    raise exception 'Akses toko ini sedang dinonaktifkan. Hubungi pengelola BarberSync.';
  end if;
  if allowed is not null and not (p.role = any(allowed)) then
    raise exception 'Akses ditolak: Anda tidak memiliki izin untuk aksi ini.';
  end if;
  return p.role;
end $$;

create or replace function app_assert(allowed text[]) returns text
language plpgsql security definer set search_path = public as $$
declare v_role text := app_assert_view(allowed);
begin
  if allowed is not null and tenant_plan_status(current_tenant_id()) = 'expired' then
    raise exception 'Masa langganan toko ini sudah berakhir. Data tetap aman dan bisa dilihat, tetapi data baru tidak bisa disimpan sampai langganan diperpanjang.';
  end if;
  return v_role;
end $$;

-- 3. modul ikut paket
create or replace function require_module(p_module text) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform plan_assert(p_module);
  if not has_module(p_module) then
    raise exception 'Akses ditolak: hak akses modul "%" tidak diberikan untuk akun Anda.', p_module;
  end if;
end $$;

create or replace function require_any_module(p_modules text[]) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare m text;
begin
  if not exists (select 1 from unnest(p_modules) x where plan_has(x)) then
    perform plan_assert(p_modules[1]);
  end if;
  foreach m in array p_modules loop
    if has_module(m) then return; end if;
  end loop;
  raise exception 'Akses ditolak: hak akses modul tidak diberikan untuk akun Anda.';
end $$;

create or replace function save_branch(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id text := nullif(payload->>'id', ''); v_max int; v_on boolean := coalesce(payload->>'is_active', 'true') <> 'false';
begin
  perform app_assert(array['owner']);
  if trim(coalesce(payload->>'name', '')) = '' then raise exception 'Nama cabang wajib diisi.'; end if;
  v_max := (tenant_plan_info()->>'max_branches')::int;
  if v_on and v_max is not null
     and (select count(*) from branches where is_active and (v_id is null or id <> v_id)) >= v_max then
    raise exception 'Paket toko Anda hanya mencakup % cabang aktif. Upgrade paket atau tambah cabang untuk menambah cabang.', v_max;
  end if;
  if v_id is not null and exists (select 1 from branches where id = v_id) then
    update branches set name = trim(payload->>'name'), address = coalesce(payload->>'address', ''),
           phone = coalesce(payload->>'phone', ''), is_active = v_on
     where id = v_id;
  else
    insert into branches(id, name, address, phone, is_active)
    values (gen_id('BRC'), trim(payload->>'name'), coalesce(payload->>'address', ''), coalesce(payload->>'phone', ''), true);
  end if;
  return jsonb_build_object('success', true, 'message', 'Cabang berhasil disimpan.');
end $$;

alter function tenant_plan_status(text) owner to barbersync_app;
alter function plan_has(text) owner to barbersync_app;
alter function plan_feature_label(text) owner to barbersync_app;
alter function plan_assert(text) owner to barbersync_app;
alter function tenant_plan_info() owner to barbersync_app;
alter function app_assert_view(text[]) owner to barbersync_app;
revoke all on function tenant_plan_status(text) from public;
revoke all on function plan_has(text) from public;
revoke all on function plan_feature_label(text) from public;
revoke all on function plan_assert(text) from public;
revoke all on function tenant_plan_info() from public;
revoke all on function app_assert_view(text[]) from public;

-- 4. tambalan pada fungsi yang ada (pola anchor seperti migrasi sebelumnya)
create or replace function pg_temp.tambal(p_fn text, p_old text, p_new text) returns void
language plpgsql as $f$
declare d text := pg_get_functiondef(p_fn::regprocedure);
begin
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor % tidak ditemukan / tidak unik: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $f$;

select pg_temp.tambal('public.has_module(text)',
  $a$begin
  select role into v_role from profiles$a$,
  $a$begin
  if not plan_has(p_module) then return false; end if;
  select role into v_role from profiles$a$);

-- fitur per paket pada fungsi simpan
do $$
declare r record;
begin
  for r in select * from (values
      ('save_expense(jsonb)', 'expenses'), ('delete_expense(text)', 'expenses'),
      ('save_employee_advance(jsonb)', 'advances'), ('request_employee_advance(jsonb)', 'advances'),
      ('review_employee_advance(jsonb)', 'advances'), ('set_employee_advance_repaid(text,boolean)', 'advances'),
      ('delete_employee_advance(text)', 'advances'), ('cancel_employee_advance_request(text)', 'advances'),
      ('save_permissions(jsonb)', 'permissions'), ('save_user_permissions(jsonb)', 'permissions'),
      ('reset_user_permissions(uuid)', 'permissions'), ('save_barber_slot(jsonb)', 'booking_slots')) v(fn, feat)
  loop
    perform pg_temp.tambal('public.' || r.fn,
      substring(pg_get_functiondef(('public.' || r.fn)::regprocedure) from 'app_assert\(array\[[^]]*\]\);'),
      substring(pg_get_functiondef(('public.' || r.fn)::regprocedure) from 'app_assert\(array\[[^]]*\]\);')
        || ' perform plan_assert(' || quote_literal(r.feat) || ');');
  end loop;
end $$;

-- laporan tetap bisa dibuka saat langganan habis
select pg_temp.tambal('public.list_employee_advances()', 'app_assert(', 'app_assert_view(');
select pg_temp.tambal('public.payroll_rows(text)', 'app_assert(', 'app_assert_view(');
select pg_temp.tambal('public.shift_report(text)', 'app_assert(', 'app_assert_view(');
select pg_temp.tambal('public.staff_barber_slots(text,text,text)', 'app_assert(', 'app_assert_view(');

-- batas staf
select pg_temp.tambal('public.save_barber(jsonb)',
  $a$  insert into barbers(id, user_id, name, specialty, commission_type, commission_value, bonus_target,$a$,
  $a$  if (select count(*) from barbers where archived_at is null) >= (tenant_plan_info()->>'max_staff')::int then
    raise exception 'Paket toko Anda hanya mencakup % staf. Arsipkan staf yang sudah tidak bekerja, atau upgrade paket / tambah staf.',
      tenant_plan_info()->>'max_staff';
  end if;
  insert into barbers(id, user_id, name, specialty, commission_type, commission_value, bonus_target,$a$);

-- poin pelanggan
select pg_temp.tambal('public.create_transaction(jsonb)',
  $a$      v_redeem_rp := coalesce(nullif(payload->>'redeem_points_rp', '')::numeric, 0);$a$,
  $a$      v_redeem_rp := coalesce(nullif(payload->>'redeem_points_rp', '')::numeric, 0);
      if not plan_has('loyalty') then
        if v_redeem_rp > 0 then perform plan_assert('loyalty'); end if;
        v_earn := 0;
      end if;$a$);

-- booking online publik
select pg_temp.tambal('public.public_create_booking(jsonb)',
  $a$  if coalesce(payload->>'website', '') <> '' then
    raise exception 'Permintaan tidak valid.';
  end if;$a$,
  $a$  if coalesce(payload->>'website', '') <> '' then
    raise exception 'Permintaan tidak valid.';
  end if;
  if not plan_has('booking') or tenant_plan_status(app_tenant_id()) = 'expired' then
    raise exception 'Booking online belum tersedia untuk toko ini. Silakan hubungi barbershop langsung.';
  end if;$a$);
select pg_temp.tambal('public.public_booking_options()',
  $a$    'max_days', 30,$a$,
  $a$    'max_days', 30,
    'booking_enabled', plan_has('booking') and coalesce(tenant_plan_status(app_tenant_id()), 'active') <> 'expired',$a$);

-- data aplikasi membawa info paket
select pg_temp.tambal('public.get_all_app_data()',
  $a$    'archivedCustomers', (select$a$,
  $a$    'plan', tenant_plan_info(),
    'archivedCustomers', (select$a$);

-- toko baru: masa coba Pro 14 hari
select pg_temp.tambal('public.platform_create_tenant(jsonb)',
  $a$insert into tenants(id, slug, name) values (v_tenant, v_slug, v_name);$a$,
  $a$insert into tenants(id, slug, name, plan, is_trial, plan_until)
  values (v_tenant, v_slug, v_name, 'pro', true, today_wib()::date + 14);$a$);

select pg_temp.tambal('public.platform_list_tenants()',
  $a$      'branches', (select count(*) from branches b where b.tenant_id = t.id),$a$,
  $a$      'plan', t.plan, 'plan_until', t.plan_until, 'is_trial', t.is_trial,
      'extra_branches', t.extra_branches, 'extra_staff', t.extra_staff,
      'discount_pct', t.discount_pct, 'plan_note', t.plan_note,
      'plan_status', (select case
          when t.plan_until is null or today_wib()::date <= t.plan_until then 'active'
          when today_wib()::date <= t.plan_until + 7 then 'grace' else 'expired' end),
      'branches', (select count(*) from branches b where b.tenant_id = t.id),$a$);

-- 5. fungsi platform baru (dipanggil edge function platform-tenants, milik postgres)
create or replace function platform_list_plans() returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'is_public', is_public,
      'price_month', price_month, 'max_branches', max_branches, 'max_staff', max_staff,
      'features', features) order by sort), '[]'::jsonb)
  from plans
$$;

create or replace function platform_set_tenant_plan(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_t text := coalesce(payload->>'tenant_id', '');
  v_plan text := coalesce(payload->>'plan', '');
  v_until date; v_eb int; v_es int; v_disc int;
  v_trial boolean := coalesce((payload->>'is_trial')::boolean, false);
  v_note text := left(btrim(coalesce(payload->>'plan_note', '')), 300);
  v_name text;
begin
  if not exists (select 1 from tenants where id = v_t) then raise exception 'Toko tidak ditemukan.'; end if;
  select name into v_name from plans where id = v_plan;
  if v_name is null then raise exception 'Paket tidak dikenal.'; end if;
  begin
    v_until := nullif(btrim(coalesce(payload->>'plan_until', '')), '')::date;
    v_eb := coalesce(nullif(btrim(coalesce(payload->>'extra_branches', '')), '')::int, 0);
    v_es := coalesce(nullif(btrim(coalesce(payload->>'extra_staff', '')), '')::int, 0);
    v_disc := coalesce(nullif(btrim(coalesce(payload->>'discount_pct', '')), '')::int, 0);
  exception when others then
    raise exception 'Isian tanggal atau angka tidak valid.';
  end;
  if v_eb < 0 or v_es < 0 then raise exception 'Tambahan cabang/staf tidak boleh negatif.'; end if;
  if v_disc not between 0 and 100 then raise exception 'Diskon harus 0 sampai 100 persen.'; end if;
  if v_trial and v_until is null then raise exception 'Masa coba harus punya tanggal berakhir.'; end if;
  update tenants set plan = v_plan, plan_until = v_until, is_trial = v_trial, extra_branches = v_eb,
         extra_staff = v_es, discount_pct = v_disc, plan_note = v_note
   where id = v_t;
  insert into activity_logs(tenant_id, id, user_id, action, details)
  values (v_t, gen_id('ACT'), 'SYSTEM', 'SET_PLAN',
          'Paket diatur pengelola platform: ' || v_name || case when v_trial then ' (masa coba)' else '' end
          || case when v_until is null then ', tanpa batas waktu' else ', sampai ' || v_until end);
  return jsonb_build_object('success', true, 'message', 'Paket toko berhasil disimpan.');
end $$;

revoke all on function platform_list_plans() from public, anon, authenticated;
revoke all on function platform_set_tenant_plan(jsonb) from public, anon, authenticated;
grant execute on function platform_list_plans() to service_role;
grant execute on function platform_set_tenant_plan(jsonb) to service_role;
