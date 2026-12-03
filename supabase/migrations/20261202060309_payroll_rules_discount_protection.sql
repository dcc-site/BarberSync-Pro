insert into shop_settings(key, value) values ('commission_min_per_service', '10000')
on conflict (key) do nothing;

do $do$ declare d text; begin
  select pg_get_functiondef('public.create_transaction(jsonb)'::regprocedure) into d;
  if position('commission_min_per_service' in d) = 0 then
    if position(E'  v_branch text;\nbegin' in d) = 0 then raise exception 'Anchor declare create_transaction'; end if;
    d := replace(d, E'  v_branch text;\nbegin', E'  v_branch text;\n  v_gross_item numeric; v_net_item numeric; v_comm_full numeric; v_comm_disc numeric; v_min_comm numeric;\nbegin');
    if position($a$    if it->>'item_type' = 'service' then
      select * into brb from barbers where id = it->>'barber_id';
      if brb.commission_type = 'percent' then
        v_comm := round(v_itemsub * brb.commission_value / 100);
      else
        v_comm := brb.commission_value * v_qty;
      end if;
    end if;$a$ in d) = 0 then raise exception 'Anchor komisi create_transaction'; end if;
    d := replace(d, $a$    if it->>'item_type' = 'service' then
      select * into brb from barbers where id = it->>'barber_id';
      if brb.commission_type = 'percent' then
        v_comm := round(v_itemsub * brb.commission_value / 100);
      else
        v_comm := brb.commission_value * v_qty;
      end if;
    end if;$a$, $b$    if it->>'item_type' = 'service' then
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
    end if;$b$);
    execute d;
  end if;
end $do$;

create table if not exists payroll_protection (
  barber_id text not null references barbers(id) on delete cascade,
  period_month text not null,
  eligible boolean not null default false,
  note text not null default '',
  updated_by uuid,
  updated_at text not null default now_wib(),
  primary key (barber_id, period_month)
);
alter table payroll_protection enable row level security;
revoke all on payroll_protection from anon, authenticated;
grant all on payroll_protection to service_role;

create or replace function set_payroll_protection(payload jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_month text := payload->>'period_month'; v_b text := payload->>'barber_id';
        v_ok boolean := coalesce(payload->>'eligible', 'false') = 'true'; v_name text;
begin
  perform app_assert(array['owner']);
  if v_month is null or v_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then raise exception 'Periode bulan tidak valid.'; end if;
  select name into v_name from barbers where id = v_b;
  if v_name is null then raise exception 'Data staf tidak ditemukan.'; end if;
  insert into payroll_protection(barber_id, period_month, eligible, note, updated_by, updated_at)
  values (v_b, v_month, v_ok, left(trim(coalesce(payload->>'note', '')), 200), auth.uid(), now_wib())
  on conflict (barber_id, period_month) do update
    set eligible = excluded.eligible, note = excluded.note, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
  perform log_activity('PAYROLL_PROTECTION', (case when v_ok then 'Mengaktifkan' else 'Menonaktifkan' end) ||
                       ' proteksi gaji ' || v_name || ' bulan ' || v_month);
  return jsonb_build_object('success', true, 'message',
    case when v_ok then 'Proteksi gaji ' || v_name || ' berlaku untuk bulan ini.'
         else 'Proteksi gaji ' || v_name || ' tidak berlaku untuk bulan ini.' end);
end $$;
revoke all on function set_payroll_protection(jsonb) from public, anon;
grant execute on function set_payroll_protection(jsonb) to authenticated;

create or replace function payroll_calc(p_barber text, p_month text) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  b barbers%rowtype;
  v_rev numeric := 0; v_comm numeric := 0; v_cnt int := 0;
  v_prot numeric := 0; v_bonus numeric := 0; v_base numeric := 0; v_total numeric;
  v_paid numeric := 0; v_unpaid numeric := 0;
  v_pbase numeric := 0; v_pcomm numeric := 0; v_pbonus numeric := 0;
  v_elig boolean := false; v_elig_note text := ''; v_elig_set boolean := false;
begin
  if p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then raise exception 'Periode bulan tidak valid.'; end if;
  select * into b from barbers where id = p_barber;
  if not found then raise exception 'Data staf tidak ditemukan.'; end if;

  select coalesce(sum(i.subtotal), 0), coalesce(sum(i.commission_amount), 0), count(*)
    into v_rev, v_comm, v_cnt
    from transaction_items i join transactions t on t.id = i.transaction_id
   where i.barber_id = p_barber and i.item_type = 'service'
     and t.status = 'paid' and left(t.created_at, 7) = p_month;

  select eligible, note, true into v_elig, v_elig_note, v_elig_set
    from payroll_protection where barber_id = p_barber and period_month = p_month;
  v_elig := coalesce(v_elig, false);

  if v_elig and coalesce(b.salary_protection, 0) > 0 and v_comm < b.salary_protection then
    v_prot := b.salary_protection - v_comm;
  end if;
  if coalesce(b.bonus_amount, 0) > 0 and (coalesce(b.bonus_target, 0) = 0 or v_rev >= b.bonus_target) then
    v_bonus := case when b.bonus_type = 'percent' then round(v_rev * b.bonus_amount / 100) else b.bonus_amount end;
  end if;
  v_base := coalesce(b.base_salary, 0);
  v_total := v_base + v_comm + v_prot + v_bonus;

  select coalesce(sum(total_paid) filter (where status = 'paid'), 0),
         coalesce(sum(total_paid) filter (where status <> 'paid'), 0),
         coalesce(sum(base_salary), 0), coalesce(sum(total_commission), 0), coalesce(sum(bonus_amount), 0)
    into v_paid, v_unpaid, v_pbase, v_pcomm, v_pbonus
    from commission_payouts where barber_id = p_barber and period_month = p_month;

  return jsonb_build_object(
    'barber_id', b.id, 'name', b.name, 'staff_role', b.staff_role, 'branch_id', b.branch_id,
    'month', p_month, 'service_count', v_cnt, 'service_revenue', v_rev,
    'base_salary', v_base, 'commission', v_comm, 'protection', v_prot,
    'salary_protection', coalesce(b.salary_protection, 0),
    'protection_eligible', v_elig, 'protection_confirmed', coalesce(v_elig_set, false), 'protection_note', coalesce(v_elig_note, ''),
    'bonus', v_bonus, 'bonus_target', coalesce(b.bonus_target, 0),
    'bonus_amount_setting', coalesce(b.bonus_amount, 0), 'bonus_type', b.bonus_type,
    'commission_type', b.commission_type, 'commission_value', b.commission_value,
    'total', v_total, 'paid', v_paid, 'recorded_unpaid', v_unpaid,
    'remaining', greatest(v_total - v_paid - v_unpaid, 0),
    'overpaid', greatest(v_paid + v_unpaid - v_total, 0),
    'remaining_base', greatest(v_base - v_pbase, 0),
    'remaining_commission', greatest(v_comm + v_prot - v_pcomm, 0),
    'remaining_bonus', greatest(v_bonus - v_pbonus, 0));
end $$;
revoke all on function payroll_calc(text, text) from public, anon, authenticated;
