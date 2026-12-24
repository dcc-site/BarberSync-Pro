-- Hak akses benar-benar ditegakkan di database (hasil audit):
-- * role_modules(): modul yang berlaku untuk tiap jabatan; izin di luar itu diabaikan.
-- * Data Barber, Layanan, Produk/stok, Pengeluaran, Pelanggan, dan void ditolak bila izinnya dicabut.
-- * get_all_app_data / get_live_updates: nomor WhatsApp pelanggan, harga modal, pengeluaran, gaji staf, dan log
--   hanya dikirim ke akun yang punya izinnya.
-- * Hak akses khusus seseorang dihapus otomatis saat jabatannya diganti.
-- * Bawaan toko baru dilengkapi. Izin toko yang sudah ada tidak diubah.
create or replace function pg_temp.tambal(p_fn text, p_old text, p_new text) returns void
language plpgsql as $f$
declare d text := pg_get_functiondef(p_fn::regprocedure);
begin
  if (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'Anchor % tidak ditemukan / tidak unik: %', p_fn, left(p_old, 80);
  end if;
  execute replace(d, p_old, p_new);
end $f$;

create function role_modules(p_role text) returns text[]
language sql immutable set search_path to 'public', 'pg_temp' as $f$
  select string_to_array(case p_role
    when 'manager' then 'dashboard,pos,booking,queue,schedule,booking_slots,customers,barbers,services,products,commissions,advances,expenses,reports'
    when 'admin'   then 'dashboard,pos,booking,queue,customers,products,commissions'
    when 'barber'  then 'dashboard,pos,booking,queue,schedule,booking_slots,customers,commissions'
    else '' end, ',')
$f$;
alter function role_modules(text) owner to barbersync_app;
revoke all on function role_modules(text) from public, anon, authenticated;

create or replace function has_module(p_module text) returns boolean
language plpgsql security definer set search_path to 'public', 'pg_temp' as $f$
declare v_role text; v_mods text;
begin
  if not plan_has(p_module) then return false; end if;
  select role into v_role from profiles where id = auth.uid() and lower(status) = 'active';
  if v_role is null then return false; end if;
  if v_role = 'owner' then return true; end if;
  if not p_module = any(role_modules(v_role)) then return false; end if;

  select allowed_modules into v_mods from user_permissions where user_id = auth.uid();
  if not found then
    select allowed_modules into v_mods from permissions where role = v_role;
    if not found then
      v_mods := case v_role
        when 'manager' then 'all'
        when 'admin'   then 'dashboard,pos,booking,queue'
        when 'barber'  then 'dashboard,pos,booking,queue,commissions,schedule,booking_slots'
        else '' end;
    end if;
  end if;
  return v_mods = 'all' or p_module = any(string_to_array(v_mods, ','));
end $f$;

-- pelanggan dipakai di kasir, booking, dan antrean, bukan hanya di menu Pelanggan
create function can_see_customers() returns boolean
language sql security definer set search_path to 'public', 'pg_temp' as $f$
  select has_module('customers') or has_module('pos') or has_module('booking') or has_module('queue')
$f$;
alter function can_see_customers() owner to barbersync_app;
revoke all on function can_see_customers() from public, anon, authenticated;

-- ---------- penyimpanan ----------
select pg_temp.tambal('public.save_barber(jsonb)', $a$perform app_assert(array['owner','manager']);$a$, $b$perform app_assert(array['owner','manager']); perform require_module('barbers');$b$);
select pg_temp.tambal('public.save_service(jsonb)', $a$perform app_assert(array['owner','manager']);$a$, $b$perform app_assert(array['owner','manager']); perform require_module('services');$b$);
select pg_temp.tambal('public.save_product(jsonb)', $a$v_name := app_assert(array['owner','manager']);$a$, $b$v_name := app_assert(array['owner','manager']); perform require_module('products');$b$);
select pg_temp.tambal('public.adjust_product_stock(text,numeric,text)', $a$perform app_assert(array['owner','manager','admin']);$a$, $b$perform app_assert(array['owner','manager','admin']); perform require_module('products');$b$);
select pg_temp.tambal('public.save_expense(jsonb)', $a$perform plan_assert('expenses');$a$, $b$perform require_module('expenses');$b$);
select pg_temp.tambal('public.delete_customer(text)', $a$perform app_assert(array['owner','manager']);$a$, $b$perform app_assert(array['owner','manager']); perform require_module('customers');$b$);
select pg_temp.tambal('public.merge_customers(text[])', $a$perform app_assert(array['owner','manager']);$a$, $b$perform app_assert(array['owner','manager']); perform require_module('customers');$b$);
select pg_temp.tambal('public.void_transaction(text,text)', $a$perform app_assert(array['owner','manager']);$a$, $b$perform app_assert(array['owner','manager']); perform require_module('pos');$b$);
select pg_temp.tambal('public.save_customer(jsonb)', $a$v_role := app_assert(array['owner','manager','admin','barber']);$a$,
$b$v_role := app_assert(array['owner','manager','admin','barber']);
  if not can_see_customers() then raise exception 'Akses ditolak: hak akses modul "customers" tidak diberikan untuk akun Anda.'; end if;$b$);
select pg_temp.tambal('public.update_barber_status(text,text)', $a$perform app_assert(array['owner','manager','admin','barber']);$a$,
$b$perform app_assert(array['owner','manager','admin','barber']);
  if not has_module('barbers') and not exists (select 1 from barbers where id = p_id and user_id = auth.uid()) then
    raise exception 'Akses ditolak: hak akses modul "barbers" tidak diberikan untuk akun Anda.';
  end if;$b$);

-- ---------- pengaturan hak akses ----------
create or replace function save_permissions(payload jsonb) returns jsonb
language plpgsql security definer set search_path to 'public' as $f$
declare r text; v text; v_old text; v_changed text[] := '{}';
begin
  perform app_assert(array['owner']); perform plan_assert('permissions');
  foreach r in array array['manager', 'admin', 'barber'] loop
    continue when not coalesce(payload, '{}'::jsonb) ? r;
    v := coalesce(payload->>r, '');
    if v <> 'all' then
      select coalesce(string_agg(m, ',' order by o), '') into v
        from unnest(role_modules(r)) with ordinality x(m, o) where m = any(string_to_array(v, ','));
    end if;
    select allowed_modules into v_old from permissions where role = r;
    if v_old is distinct from v then
      v_changed := v_changed || case r when 'manager' then 'Manajer' when 'admin' then 'Kasir' else 'Barber' end;
    end if;
    insert into permissions(role, allowed_modules) values (r, v)
    on conflict (tenant_id, role) do update set allowed_modules = excluded.allowed_modules;
  end loop;
  perform log_activity('UPDATE_PERMISSIONS', 'Memperbarui hak akses ' || coalesce(nullif(array_to_string(v_changed, ', '), ''), '(tanpa perubahan)'));
  return jsonb_build_object('success', true, 'message', 'Hak akses berhasil disimpan.');
end $f$;

select pg_temp.tambal('public.save_user_permissions(jsonb)', $a$    if not (m = any(v_clean)) then$a$, $b$    if m = any(role_modules(v_target.role)) and not (m = any(v_clean)) then$b$);

-- hak khusus dibuat untuk jabatan lama. Berjalan dengan hak pemanggil (service_role dari fungsi akun admin-users)
create function profiles_role_changed() returns trigger
language plpgsql set search_path to 'public', 'pg_temp' as $f$
begin
  delete from user_permissions where user_id = new.id;
  return null;
end $f$;
alter function profiles_role_changed() owner to barbersync_app;
revoke all on function profiles_role_changed() from public, anon, authenticated;
create trigger profiles_role_changed after update of role on profiles for each row
  when (old.role is distinct from new.role) execute function profiles_role_changed();

-- ---------- data yang dikirim ke aplikasi ----------
select pg_temp.tambal('public.get_all_app_data()', $a$  v_home text;
begin$a$, $b$  v_home text;
  v_cust boolean; v_cost boolean; v_exp boolean; v_pay boolean;
begin$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$  v_home := my_branch();
$a$, $b$  v_home := my_branch();
  v_cust := can_see_customers();
  v_cost := has_module('products') or has_module('reports');
  v_exp := v_priv and (has_module('expenses') or has_module('reports'));
  v_pay := v_priv and (has_module('barbers') or has_module('commissions'));
$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$'name', u.name, 'email', u.email,$a$,
  $b$'name', u.name, 'email', case when has_module('barbers') or u.id = v_uid then u.email else '' end,$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$case when v_priv or b.user_id = v_uid then to_jsonb(b)$a$, $b$case when v_pay or b.user_id = v_uid then to_jsonb(b)$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$jsonb_agg(to_jsonb(c) order by c.created_at)$a$,
  $b$jsonb_agg(case when v_cust then to_jsonb(c) else to_jsonb(c) || '{"phone":"","hair_notes":""}' end order by c.created_at)$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$'name', c.name, 'phone', c.phone,$a$, $b$'name', c.name, 'phone', case when v_cust then c.phone else '' end,$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$jsonb_agg(to_jsonb(p) order by p.id)$a$,
  $b$jsonb_agg(case when v_cost then to_jsonb(p) else to_jsonb(p) - 'cost_price' end order by p.id)$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$from stock_logs l where v_role <> 'barber'$a$, $b$from stock_logs l where v_cost$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$'expenses', case when v_priv then$a$, $b$'expenses', case when v_exp then$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$'[]'::jsonb) from permissions pm)$a$, $b$'[]'::jsonb) from permissions pm where v_role in ('owner', pm.role))$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$case when v_role in ('owner','manager','admin') then$a$, $b$case when v_role = 'owner' then$b$);
select pg_temp.tambal('public.get_all_app_data()', $a$from (select * from activity_logs where v_priv or action !~ '^(PAYROLL_|ADVANCE_|DELETE_PAYOUT|BARBER_PAY)' order by$a$, $b$from (select * from activity_logs order by$b$);
select pg_temp.tambal('public.get_live_updates()', $a$jsonb_agg(to_jsonb(c) order by c.created_at)$a$,
  $b$jsonb_agg(case when can_see_customers() then to_jsonb(c) else to_jsonb(c) || '{"phone":"","hair_notes":""}' end order by c.created_at)$b$);

-- ---------- bawaan toko baru ----------
select pg_temp.tambal('public.platform_create_tenant(jsonb)', $a$'dashboard,pos,booking,queue,customers,commissions,reports,permissions'$a$, $b$array_to_string(role_modules('manager'), ',')$b$);
select pg_temp.tambal('public.platform_create_tenant(jsonb)', $a$'dashboard,pos,booking,queue,commissions'$a$, $b$'dashboard,pos,booking,queue,schedule,booking_slots,commissions'$b$);
