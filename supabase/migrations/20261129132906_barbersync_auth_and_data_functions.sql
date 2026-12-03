create or replace function app_assert(allowed text[]) returns text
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
  if allowed is not null and not (p.role = any(allowed)) then
    raise exception 'Akses ditolak: Anda tidak memiliki izin untuk aksi ini.';
  end if;
  return p.role;
end $$;

create or replace function log_activity(p_action text, p_details text) returns void
language plpgsql security definer set search_path = public as $$
begin
  insert into activity_logs(id, user_id, action, details)
  values (gen_id('ACT'), coalesce(auth.uid()::text, 'SYSTEM'), p_action, coalesce(p_details, ''));
end $$;

create or replace function get_my_profile() returns jsonb
language plpgsql security definer set search_path = public as $$
declare p profiles%rowtype; b barbers%rowtype;
begin
  perform app_assert(null);
  select * into p from profiles where id = auth.uid();
  select * into b from barbers where user_id = auth.uid() limit 1;
  perform log_activity('LOGIN', 'Pengguna masuk ke sistem');
  return jsonb_build_object(
    'id', p.id, 'name', p.name, 'email', p.email, 'role', p.role, 'status', p.status,
    'barberProfile', case when b.id is null then null else to_jsonb(b) end
  );
end $$;

create or replace function get_all_app_data() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_role text;
  v_uid uuid := auth.uid();
  v_priv boolean;
  v_my_barber text;
begin
  v_role := app_assert(null);
  v_priv := v_role in ('owner', 'manager');
  select id into v_my_barber from barbers where user_id = v_uid limit 1;

  return jsonb_build_object(
    'serverDate', today_wib(),
    'users', case when v_priv then
      (select coalesce(jsonb_agg(jsonb_build_object(
          'id', u.id, 'name', u.name, 'email', u.email, 'role', u.role,
          'status', u.status, 'created_at', u.created_at, 'initial_password', ''
        ) order by u.created_at), '[]'::jsonb) from profiles u)
      else '[]'::jsonb end,
    'barbers', (select coalesce(jsonb_agg(
        case when v_priv or b.user_id = v_uid then to_jsonb(b)
             else to_jsonb(b) - array['base_salary','salary_protection','bonus_target','bonus_amount','bonus_type','commission_type','commission_value']
        end order by b.id), '[]'::jsonb) from barbers b),
    'customers', (select coalesce(jsonb_agg(to_jsonb(c) order by c.created_at), '[]'::jsonb) from customers c),
    'services', (select coalesce(jsonb_agg(to_jsonb(s) order by s.id), '[]'::jsonb) from services s),
    'products', (select coalesce(jsonb_agg(to_jsonb(p) order by p.id), '[]'::jsonb) from products p),
    'appointments', (select coalesce(jsonb_agg(to_jsonb(a) order by a.appointment_date, a.appointment_time), '[]'::jsonb) from appointments a),
    'transactions', (select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at), '[]'::jsonb)
        from transactions t
        where v_role <> 'barber'
           or t.cashier_id = v_uid
           or exists (select 1 from transaction_items i where i.transaction_id = t.id and i.barber_id = v_my_barber)),
    'transactionItems', (select coalesce(jsonb_agg(to_jsonb(i) order by i.id), '[]'::jsonb)
        from transaction_items i
        where v_role <> 'barber' or i.barber_id = v_my_barber),
    'stockLogs', (select coalesce(jsonb_agg(to_jsonb(l) order by l.created_at), '[]'::jsonb)
        from stock_logs l where v_role <> 'barber'),
    'commissionPayouts', (select coalesce(jsonb_agg(to_jsonb(cp) order by cp.id), '[]'::jsonb)
        from commission_payouts cp where v_role <> 'barber' or cp.barber_id = v_my_barber),
    'expenses', case when v_priv then
        (select coalesce(jsonb_agg(to_jsonb(e) order by e.expense_date, e.created_at), '[]'::jsonb) from expenses e)
        else '[]'::jsonb end,
    'branches', (select coalesce(jsonb_agg(to_jsonb(br) order by br.id), '[]'::jsonb) from branches br),
    'permissions', (select coalesce(jsonb_agg(to_jsonb(pm)), '[]'::jsonb) from permissions pm),
    'activityLogs', case when v_role in ('owner','manager','admin') then
        (select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]'::jsonb)
           from (select * from activity_logs order by created_at desc limit 50) x)
        else '[]'::jsonb end,
    'settings', (select coalesce(jsonb_object_agg(ss.key, ss.value), '{}'::jsonb) from shop_settings ss)
  );
end $$;
